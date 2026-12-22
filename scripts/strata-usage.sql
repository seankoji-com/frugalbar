-- Run against the active LiteLLM PostgreSQL primary with psql -XqAt and
-- ON_ERROR_STOP=1. The only result is one aggregate JSON object.
BEGIN READ ONLY;
SET LOCAL statement_timeout = '60s';
SET LOCAL TIME ZONE 'UTC';
SELECT NOT pg_is_in_recovery() AS is_primary \gset
\if :is_primary
WITH clock AS (
    SELECT date_trunc('second', CURRENT_TIMESTAMP) AS until_at,
           date_bin('5 minutes', CURRENT_TIMESTAMP, TIMESTAMPTZ '2000-01-01') AS chart_end
), spend AS (
    SELECT model_group AS route, model_id AS deployment, "startTime" AT TIME ZONE 'UTC' AS started,
           prompt_tokens,
           -- A zero can be a logging default. Count it only when the usage
           -- object confirms zero output and accounts for the entire total.
           CASE WHEN completion_tokens > 0 THEN completion_tokens
                WHEN completion_tokens = 0 AND prompt_tokens > 0 AND total_tokens = prompt_tokens
                 AND metadata::jsonb #> '{usage_object,completion_tokens}' = '0'::jsonb
                 AND metadata::jsonb #> '{usage_object,total_tokens}' = to_jsonb(total_tokens)
                THEN 0 END AS completion_tokens,
           CASE WHEN "startTime" >= (chart_end - INTERVAL '6 hours') AT TIME ZONE 'UTC'
                THEN metadata::jsonb #> '{usage_object,prompt_tokens_details,cached_tokens}' END AS cached
    FROM public."LiteLLM_SpendLogs" CROSS JOIN clock
    WHERE "startTime" >= (until_at - interval '7 days') AT TIME ZONE 'UTC'
      AND "startTime" < until_at AT TIME ZONE 'UTC'
      AND status = 'success'
      -- Every deployment on these routes is counted. `served_locally` below says
      -- which of them are Qwen4.
      AND model_group IN (
          'local-flash-next', 'review-flash', 'review-free', 'hindsight-flash', 'qwen4-35b-a3b'
      )
      AND model_id IS NOT NULL AND model_id <> ''
), routes AS (
    SELECT route, deployment, count(*) AS requests,
           CASE WHEN count(prompt_tokens) = count(*) AND min(prompt_tokens) > 0
                THEN sum(prompt_tokens) END AS input_tokens,
           CASE WHEN count(completion_tokens) = count(*)
                THEN sum(completion_tokens) END AS output_tokens
    FROM spend
    GROUP BY route, deployment
), chart_spend AS (
    SELECT date_bin('5 minutes', started, chart_end) AS bucket,
           prompt_tokens AS input_tokens,
           completion_tokens AS output_tokens,
           -- Qwen4 is every strata-* deployment, whichever route requested it, plus the
           -- local-flash-next deployment. Any other deployment on a counted route is an
           -- offload. This records who served the request, not why.
           (left(deployment, 7) = 'strata-' OR deployment = 'local-flash-next') AS served_locally,
           -- The proxy's response-cache flag is a different metric. Only take
           -- an explicit prompt-cache count from the provider usage metadata.
           CASE WHEN jsonb_typeof(cached) = 'number' AND cached::text ~ '^[0-9]{1,18}$'
                THEN CASE WHEN cached::text::bigint <= prompt_tokens THEN cached::text::bigint END
           END AS cached_input_tokens
    FROM spend CROSS JOIN clock
    WHERE started >= chart_end - INTERVAL '6 hours' AND started < chart_end
), chart_buckets AS (
    SELECT bucket, count(chart_spend.bucket) AS requests,
           count(chart_spend.bucket) FILTER (WHERE served_locally) AS local_requests,
           CASE WHEN count(chart_spend.bucket) = 0 THEN 0
                WHEN count(input_tokens) = count(chart_spend.bucket)
                 AND count(output_tokens) = count(chart_spend.bucket)
                 AND min(input_tokens) > 0
                THEN sum(input_tokens) + sum(output_tokens) END AS tokens,
           -- Only split a total that was fully counted. The local share of a complete
           -- total is complete too, and is 0 when nothing was served locally.
           CASE WHEN count(chart_spend.bucket) = 0 THEN 0
                WHEN count(input_tokens) = count(chart_spend.bucket)
                 AND count(output_tokens) = count(chart_spend.bucket)
                 AND min(input_tokens) > 0
                THEN COALESCE(sum(input_tokens + output_tokens) FILTER (WHERE served_locally), 0) END AS local_tokens,
           CASE WHEN count(input_tokens) = count(chart_spend.bucket) AND min(input_tokens) > 0
                THEN sum(input_tokens) END AS input_tokens,
           CASE WHEN count(cached_input_tokens) = count(chart_spend.bucket) AND min(input_tokens) > 0
                 AND count(input_tokens) = count(chart_spend.bucket)
                THEN sum(cached_input_tokens) END AS cached_input_tokens
    FROM clock
    CROSS JOIN LATERAL generate_series(chart_end - INTERVAL '6 hours', chart_end - INTERVAL '5 minutes',
                                      INTERVAL '5 minutes') AS intervals(bucket)
    LEFT JOIN chart_spend USING (bucket)
    GROUP BY bucket
)
SELECT json_build_object(
    'version', 1,
    'generatedAt', to_char(until_at, 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    'windowStart', to_char(until_at - interval '7 days', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    'windowEnd', to_char(until_at, 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    'routes', COALESCE((SELECT json_agg(json_build_object(
        'requested', route, 'servedBy', deployment, 'requests', requests,
        'inputTokens', input_tokens, 'outputTokens', output_tokens
    ) ORDER BY route) FROM routes), '[]'::json),
    'chart', json_build_object(
        'end', to_char(chart_end, 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
        'buckets', (SELECT json_agg(json_build_object(
            'requests', requests, 'localRequests', local_requests, 'tokens', tokens,
            'localTokens', local_tokens, 'inputTokens', input_tokens,
            'cachedInputTokens', cached_input_tokens
        ) ORDER BY bucket) FROM chart_buckets)
    )
)
FROM clock;
\endif
ROLLBACK;
