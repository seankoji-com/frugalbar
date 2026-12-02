-- Run against the active LiteLLM PostgreSQL primary with psql -XqAt and
-- ON_ERROR_STOP=1. The only result is one aggregate JSON object.
BEGIN READ ONLY;
SET LOCAL statement_timeout = '60s';
SET LOCAL TIME ZONE 'UTC';
SELECT NOT pg_is_in_recovery() AS is_primary \gset
\if :is_primary
WITH clock AS (
    SELECT date_trunc('second', CURRENT_TIMESTAMP) AS until_at
), routes AS (
    SELECT model_group AS route, model_id AS deployment, count(*) AS requests,
           CASE WHEN count(prompt_tokens) = count(*) AND min(prompt_tokens) > 0
                THEN sum(prompt_tokens) END AS input_tokens,
           CASE WHEN count(completion_tokens) = count(*) AND min(completion_tokens) > 0
                THEN sum(completion_tokens) END AS output_tokens
    FROM public."LiteLLM_SpendLogs" CROSS JOIN clock
    WHERE "startTime" >= (until_at - interval '7 days') AT TIME ZONE 'UTC'
      AND "startTime" < until_at AT TIME ZONE 'UTC'
      AND status = 'success'
      AND (model_group, model_id) IN (
          ('local-flash-next', 'local-flash-next'),
          ('review-flash', 'strata-review-flash'),
          ('review-free', 'strata-review-free')
      )
    GROUP BY model_group, model_id
)
SELECT json_build_object(
    'version', 1,
    'generatedAt', to_char(until_at, 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    'windowStart', to_char(until_at - interval '7 days', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    'windowEnd', to_char(until_at, 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    'routes', COALESCE((SELECT json_agg(json_build_object(
        'requested', route, 'servedBy', deployment, 'requests', requests,
        'inputTokens', input_tokens, 'outputTokens', output_tokens
    ) ORDER BY route) FROM routes), '[]'::json)
)
FROM clock;
\endif
ROLLBACK;
