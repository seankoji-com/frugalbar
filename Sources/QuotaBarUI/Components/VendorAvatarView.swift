import SwiftUI
import AppKit
import CoreImage
import QuotaBarCore

/// Official branded vector and pixel definitions for each vendor.
public enum VendorSVGLogo {
    public static func nsImage(for vendor: VendorIdentifier) -> NSImage? {
        let svg = svgString(for: vendor)
        if let data = svg.data(using: .utf8), let img = NSImage(data: data) {
            return img
        }
        if let base64 = base64Png(for: vendor),
           let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
           let img = NSImage(data: data) {
            return img
        }
        return nil
    }

    public static func base64Png(for vendor: VendorIdentifier) -> String? {
        VendorAssetData.base64Png(for: vendor)
    }

    public static func svgString(for vendor: VendorIdentifier) -> String {
        switch vendor {
        case .claude, .antigravityClaude:
            return """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 3.5 24 17" width="24" height="24">
              <path clip-rule="evenodd"
                    d="M20.998 10.949H24v3.102h-3v3.028h-1.487V20H18v-2.921h-1.487V20H15v-2.921H9V20H7.488v-2.921H6V20H4.487v-2.921H3V14.05H0V10.95h3V5h17.998v5.949zM6 10.949h1.488V8.102H6v2.847zm10.51 0H18V8.102h-1.49v2.847z"
                    fill="#D97757"
                    fill-rule="evenodd" />
            </svg>
            """
        case .openai:
            // Official mark. The source ships `fill="currentColor"` and `1em`
            // dimensions, neither of which means anything to NSImage — there is
            // no CSS context offscreen — so the fill is explicit and the badge
            // padding comes from an oversized viewBox rather than a `<g
            // transform>`, which macOS SVG support handles unevenly.
            return """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="-4 -4 32 32" width="24" height="24">
              <rect x="-4" y="-4" width="32" height="32" rx="6" fill="#10A37F"/>
              <path fill="#FFFFFF" fill-rule="evenodd"
                    d="M9.205 8.658v-2.26c0-.19.072-.333.238-.428l4.543-2.616c.619-.357 1.356-.523 2.117-.523 2.854 0 4.662 2.212 4.662 4.566 0 .167 0 .357-.024.547l-4.71-2.759a.797.797 0 00-.856 0l-5.97 3.473zm10.609 8.8V12.06c0-.333-.143-.57-.429-.737l-5.97-3.473 1.95-1.118a.433.433 0 01.476 0l4.543 2.617c1.309.76 2.189 2.378 2.189 3.948 0 1.808-1.07 3.473-2.76 4.163zM7.802 12.703l-1.95-1.142c-.167-.095-.239-.238-.239-.428V5.899c0-2.545 1.95-4.472 4.591-4.472 1 0 1.927.333 2.712.928L8.23 5.067c-.285.166-.428.404-.428.737v6.898zM12 15.128l-2.795-1.57v-3.33L12 8.658l2.795 1.57v3.33L12 15.128zm1.796 7.23c-1 0-1.927-.332-2.712-.927l4.686-2.712c.285-.166.428-.404.428-.737v-6.898l1.974 1.142c.167.095.238.238.238.428v5.233c0 2.545-1.974 4.472-4.614 4.472zm-5.637-5.303l-4.544-2.617c-1.308-.761-2.188-2.378-2.188-3.948A4.482 4.482 0 014.21 6.327v5.423c0 .333.143.571.428.738l5.947 3.449-1.95 1.118a.432.432 0 01-.476 0zm-.262 3.9c-2.688 0-4.662-2.021-4.662-4.519 0-.19.024-.38.047-.57l4.686 2.71c.286.167.571.167.856 0l5.97-3.448v2.26c0 .19-.07.333-.237.428l-4.543 2.616c-.619.357-1.356.523-2.117.523zm5.899 2.83a5.947 5.947 0 005.827-4.756C22.287 18.339 24 15.84 24 13.296c0-1.665-.713-3.282-1.998-4.448.119-.5.19-.999.19-1.498 0-3.401-2.759-5.947-5.946-5.947-.642 0-1.26.095-1.88.31A5.962 5.962 0 0010.205 0a5.947 5.947 0 00-5.827 4.757C1.713 5.447 0 7.945 0 10.49c0 1.666.713 3.283 1.998 4.448-.119.5-.19 1-.19 1.499 0 3.401 2.759 5.946 5.946 5.946.642 0 1.26-.095 1.88-.309a5.96 5.96 0 004.162 1.713z" />
            </svg>
            """
        case .gemini, .antigravityArgon:
            return """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24" fill="none">
              <path fill="url(#gemini-grad)" d="M12 0 C12 7.2 16.8 12 24 12 C16.8 12 12 16.8 12 24 C12 16.8 7.2 12 0 12 C7.2 12 12 7.2 12 0 Z"/>
              <defs>
                <linearGradient id="gemini-grad" x1="0" y1="0" x2="24" y2="24" gradientUnits="userSpaceOnUse">
                  <stop offset="0.0" stop-color="#FF5555"/>
                  <stop offset="0.25" stop-color="#E8C838"/>
                  <stop offset="0.6" stop-color="#38A8F8"/>
                  <stop offset="1.0" stop-color="#28B868"/>
                </linearGradient>
              </defs>
            </svg>
            """
        case .opencode:
            return """
            <svg viewBox="0 0 24 24" width="24" height="24" fill="none" xmlns="http://www.w3.org/2000/svg">
              <rect width="24" height="24" rx="4.5" fill="#0f0f11"/>
              <rect x="5.5" y="3.5" width="13" height="17" rx="1.5" fill="#EDEDED"/>
              <rect x="7.5" y="5.5" width="9" height="5" fill="#18181b"/>
              <rect x="7.5" y="10.5" width="9" height="7.5" fill="#4B4B4B"/>
            </svg>
            """
        case .copilot:
            return """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 84" width="24" height="24" fill="none">
              <rect width="100" height="84" rx="18" fill="#18181b"/>
              <path d="M60.18,50.87c2.29,0,4.15,1.86,4.15,4.15v8.3c0,2.29-1.86,4.15-4.15,4.15s-4.15-1.86-4.15-4.15v-8.3c0-2.29,1.86-4.15,4.15-4.15Z" fill="#ffffff"/>
              <path d="M43.59,55.02c0-2.29-1.86-4.15-4.15-4.15s-4.15,1.86-4.15,4.15v8.3c0,2.29,1.86,4.15,4.15,4.15s4.15-1.86,4.15-4.15v-8.3Z" fill="#ffffff"/>
              <path d="M99.19,62.25c-3.57,6.2-24.29,20.83-49.42,20.83S3.91,68.45.35,62.25c-.26-.45-.35-.97-.35-1.49v-11.03c0-.46.07-.91.24-1.34,1.54-3.87,5.58-9.5,10.8-11.01.69-1.78,1.72-4.37,2.67-6.29-.16-1.47-.22-2.98-.22-4.5,0-5.52,1.17-10.36,4.69-13.96,1.65-1.68,3.69-2.97,6.11-3.95C30.1,3.96,38.36,0,49.68,0s19.76,3.96,25.56,8.68c2.42.97,4.46,2.26,6.11,3.95,3.52,3.6,4.69,8.44,4.69,13.96,0,1.53-.06,3.04-.22,4.5.96,1.92,1.98,4.51,2.67,6.29,5.22,1.51,9.26,7.14,10.8,11.01.17.42.24.88.24,1.34v11.03c0,.52-.08,1.04-.35,1.49ZM53.14,25.25c-.18-1.37-.26-2.61-.26-3.7v-.09c0-3.19.7-5.27,1.82-6.54,1.41-1.62,4.34-2.86-10.5-2.19,6.24.68,9.73,2.22,11.71,4.25,1.92,1.96,2.92,4.89,2.92,9.61,0,5.02-.72,7.99-2.31,9.79-1.51,1.72-4.49,3.11-11.02,3.11-5.02,0-7.88-1.63-9.72-3.89-1.97-2.42-3.08-5.97-3.64-10.35ZM46.4,25.25c.18-1.37.26-2.61.26-3.7v-.09c0-3.19-.7-5.27-1.82-6.54-1.41-1.62-4.34-2.86-10.5-2.19-6.24.68-9.73,2.22-11.71,4.25-1.92,1.96-2.92,4.89-2.92,9.61,0,5.02.72,7.99,2.31,9.79,1.51,1.72,4.49,3.11,11.02,3.11,5.02,0,7.88-1.63,9.72-3.89,1.97-2.42,3.08-5.97,3.64-10.35ZM50.48,37.41h-.31c-.38,0-.94,0-1.12,0-.44.73-.93,1.44-1.47,2.11-3.19,3.93-7.95,6.18-14.54,6.18-7.15,0-12.39-1.49-15.68-5.22-.19-.21-.35-.43-.35-.43l-.4.43v27.3c5.95,3.23,18.71,9.03,33.16,9.03s27.22-5.8,33.16-9.03v-27.3l-.4-.43s-.14.19-.35.43c-3.29,3.73-8.53,5.22-15.68,5.22-6.59,0-11.35-2.26-14.54-6.18-.54-.67-1.03-1.37-1.47-2.11Z" fill="#ffffff" fill-rule="evenodd"/>
            </svg>
            """
        case .openrouter:
            return """
            <svg viewBox="0 0 24 24" width="24" height="24" fill="none" xmlns="http://www.w3.org/2000/svg">
              <rect width="24" height="24" rx="4.5" fill="#1e1b4b"/>
              <path fill="#6366F1" d="M18.654 3.87a5.087 5.087 0 110 10.174L23.7 19.09c.64.641.187 1.737-.72 1.737H8.48a8.479 8.479 0 010-16.958h10.175zM8.479 7.26a5.087 5.087 0 100 10.176 5.087 5.087 0 000-10.175z"/>
            </svg>
            """
        case .deepseek:
            // DeepSeek's whale mark, on the brand-blue badge. Like Grok's, the
            // glyph is drawn at its native 24-unit coordinates inside a padded
            // viewBox (no `<g transform>`), so the whale does not touch the
            // rounded corners macOS renders slightly unevenly under transforms.
            return """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="-1.5 -1.5 27 27" width="24" height="24" fill="none">
              <rect x="-1.5" y="-1.5" width="27" height="27" rx="6" fill="#4D6BFE"/>
              <path fill="#FFFFFF" d="M23.748 4.651c-.254-.124-.364.113-.512.233-.051.04-.094.09-.137.137-.372.397-.806.657-1.373.626-.829-.046-1.537.214-2.163.848-.133-.782-.575-1.248-1.247-1.548-.352-.155-.708-.311-.955-.65-.172-.24-.219-.509-.305-.774-.055-.16-.11-.323-.293-.35-.2-.031-.278.136-.356.276-.313.572-.434 1.202-.422 1.84.027 1.436.633 2.58 1.838 3.393.137.094.172.187.129.323-.082.28-.18.553-.266.833-.055.179-.137.218-.328.14a5.5 5.5 0 0 1-1.737-1.179c-.857-.828-1.631-1.743-2.597-2.46a12 12 0 0 0-.689-.47c-.985-.957.13-1.743.387-1.836.27-.098.094-.433-.778-.428-.872.003-1.67.295-2.687.685a3 3 0 0 1-.465.136 9.6 9.6 0 0 0-2.883-.101c-1.885.21-3.39 1.1-4.497 2.622C.082 8.776-.231 10.854.152 13.02c.403 2.284 1.568 4.175 3.36 5.653 1.857 1.533 3.997 2.284 6.438 2.14 1.482-.085 3.132-.284 4.994-1.86.47.234.962.328 1.78.398.629.058 1.235-.031 1.705-.129.735-.155.684-.836.418-.961-2.155-1.004-1.682-.595-2.112-.926 1.095-1.295 2.768-3.598 3.284-6.733.05-.346.115-.834.108-1.114-.004-.171.035-.238.23-.257a4.2 4.2 0 0 0 1.545-.475c1.397-.763 1.96-2.016 2.093-3.517.02-.23-.004-.467-.247-.588M11.58 18.168c-2.088-1.642-3.101-2.183-3.52-2.16-.39.024-.32.472-.234.763.09.288.207.487.371.74.114.167.192.416-.113.603-.673.416-1.842-.14-1.897-.168-1.361-.801-2.5-1.86-3.301-3.306-.775-1.393-1.225-2.888-1.299-4.482-.02-.385.094-.522.477-.592a4.7 4.7 0 0 1 1.53-.038c2.131.311 3.946 1.264 5.467 2.774.868.86 1.525 1.887 2.202 2.89.72 1.066 1.494 2.082 2.48 2.915.348.291.626.513.892.677-.802.09-2.14.109-3.055-.615zm1.001-6.44a.306.306 0 0 1 .415-.287.3.3 0 0 1 .113.074.3.3 0 0 1 .086.214c0 .17-.136.307-.308.307a.303.303 0 0 1-.306-.307m3.11 1.596c-.2.081-.4.151-.591.16a1.25 1.25 0 0 1-.798-.254c-.274-.23-.47-.358-.551-.758a1.7 1.7 0 0 1 .015-.588c.07-.327-.007-.537-.238-.727-.188-.156-.426-.199-.689-.199a.6.6 0 0 1-.254-.078.253.253 0 0 1-.114-.358 1 1 0 0 1 .192-.21c.356-.202.767-.136 1.146.016.352.144.618.408 1.001.782.392.451.462.576.685.915.176.264.336.536.446.848.066.194-.02.353-.25.45"/>
            </svg>
            """
        case .refuseless:
            // Not Refuseless's own logo — none was available to copy. A neutral
            // ring-and-dot badge in the row's accent colour, so the line is
            // recognisable without imitating a mark that was never seen.
            return """
            <svg viewBox="0 0 24 24" width="24" height="24" fill="none" xmlns="http://www.w3.org/2000/svg">
              <rect width="24" height="24" rx="4.5" fill="#3a1220"/>
              <circle cx="12" cy="12" r="6" stroke="#e0527a" stroke-width="2.4"/>
              <circle cx="12" cy="12" r="1.8" fill="#e0527a"/>
            </svg>
            """
        case .grok:
            // The xAI Grok mark used since February 2025. The two `#mark` paths
            // of the official logotype carry the glyph; the rest of that SVG is
            // the "Grok" wordmark, which has no place in a 24pt badge. They are
            // drawn at their native coordinates inside a viewBox sized to the
            // mark (plus margin) so there is no `<g transform>`, which macOS
            // SVG support handles unevenly.
            return """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="-1.5 -1 36 36" width="24" height="24" fill="none">
              <rect x="-1.5" y="-1" width="36" height="36" rx="7" fill="#000000"/>
              <path fill="#ffffff" d="M13.2371 21.0407L24.3186 12.8506C24.8619 12.4491 25.6384 12.6057 25.8973 13.2294C27.2597 16.5185 26.651 20.4712 23.9403 23.1851C21.2297 25.8989 17.4581 26.4941 14.0108 25.1386L10.2449 26.8843C15.6463 30.5806 22.2053 29.6665 26.304 25.5601C29.5551 22.3051 30.562 17.8683 29.6205 13.8673L29.629 13.8758C28.2637 7.99809 29.9647 5.64871 33.449 0.844576C33.5314 0.730667 33.6139 0.616757 33.6964 0.5L29.1113 5.09055V5.07631L13.2343 21.0436"/>
              <path fill="#ffffff" d="M10.9503 23.0313C7.07343 19.3235 7.74185 13.5853 11.0498 10.2763C13.4959 7.82722 17.5036 6.82767 21.0021 8.2971L24.7595 6.55998C24.0826 6.07017 23.215 5.54334 22.2195 5.17313C17.7198 3.31926 12.3326 4.24192 8.67479 7.90126C5.15635 11.4239 4.0499 16.8403 5.94992 21.4622C7.36924 24.9165 5.04257 27.3598 2.69884 29.826C1.86829 30.7002 1.0349 31.5745 0.36364 32.5L10.9474 23.0341"/>
            </svg>
            """
        case .kiro:
            return """
            <svg viewBox="0 0 24 24" width="24" height="24" fill="none" xmlns="http://www.w3.org/2000/svg">
              <rect width="24" height="24" rx="4.5" fill="#9046ff"/>
              <path fill="#ffffff" d="M13.4 3.5L6.6 12.9h4.1l-1.1 7.6 6.8-9.4h-4.1l1.1-7.6z"/>
            </svg>
            """
        case .devpass:
            return """
            <svg viewBox="0 0 24 24" width="24" height="24" fill="none" xmlns="http://www.w3.org/2000/svg">
              <rect width="24" height="24" rx="4.5" fill="#0f3d3a"/>
              <path fill="#00b8a9" d="M4 8.5A1.5 1.5 0 015.5 7h13A1.5 1.5 0 0120 8.5v2a1.75 1.75 0 000 3.5v2A1.5 1.5 0 0118.5 17h-13A1.5 1.5 0 014 15.5v-2a1.75 1.75 0 000-3.5v-2zm5.6 1.1v4.8h1.5v-1.6h.9a1.6 1.6 0 100-3.2H9.6zm1.5 1.2h.7a.4.4 0 010 .8h-.7v-.8z"/>
            </svg>
            """
        case .commandcode:
            // Command Code's "Burple" background (#2E1B9C) with a terminal
            // prompt glyph rather than a lifted wordmark. Drawn from fills
            // only — NSImage's offscreen SVG support renders stroke styling
            // unevenly, which is why every other badge here is fill-based too.
            return """
            <svg viewBox="0 0 24 24" width="24" height="24" fill="none" xmlns="http://www.w3.org/2000/svg">
              <rect width="24" height="24" rx="4.5" fill="#2E1B9C"/>
              <path fill="#FFFFFF" d="M9.4 7.6a1.1 1.1 0 011.56 1.55L8.31 11.8l2.65 2.65a1.1 1.1 0 01-1.56 1.55l-3.42-3.42a1.1 1.1 0 010-1.56L9.4 7.6z"/>
              <rect x="12.4" y="14.2" width="5.2" height="2" rx="1" fill="#FFFFFF"/>
            </svg>
            """
        case .clinepass:
            // A brand-indigo badge with a white ticket — the pass, not a
            // lifted Cline wordmark. Fill-based, like every other badge here.
            return """
            <svg viewBox="0 0 24 24" width="24" height="24" fill="none" xmlns="http://www.w3.org/2000/svg">
              <rect width="24" height="24" rx="4.5" fill="#5B5BD6"/>
              <path fill="#FFFFFF" fill-rule="evenodd" d="M5 8.5A1.5 1.5 0 016.5 7h11A1.5 1.5 0 0119 8.5v2a1.5 1.5 0 000 3v2a1.5 1.5 0 01-1.5 1.5h-11A1.5 1.5 0 015 15.5v-2a1.5 1.5 0 000-3v-2zm8.2 1h1.2v1.2h-1.2V9.5zm0 2.2h1.2v1.2h-1.2v-1.2zm0 2.2h1.2v1.2h-1.2v-1.2z"/>
            </svg>
            """
        case .muse:
            // Meta blue with a white spark — Muse's mark for generated work,
            // not a lifted wordmark. Fill-based, like every other badge here:
            // NSImage's offscreen SVG support renders stroke styling unevenly.
            return """
            <svg viewBox="0 0 24 24" width="24" height="24" fill="none" xmlns="http://www.w3.org/2000/svg">
              <rect width="24" height="24" rx="4.5" fill="#0866FF"/>
              <path fill="#FFFFFF" d="M11.2 4.6a.5.5 0 01.95 0l1.35 3.65a.5.5 0 00.3.3l3.65 1.35a.5.5 0 010 .95l-3.65 1.35a.5.5 0 00-.3.3l-1.35 3.65a.5.5 0 01-.95 0l-1.35-3.65a.5.5 0 00-.3-.3L5.9 10.85a.5.5 0 010-.95L9.55 8.55a.5.5 0 00.3-.3l1.35-3.65z"/>
              <path fill="#FFFFFF" d="M16.9 15.1a.4.4 0 01.75 0l.5 1.35a.4.4 0 00.24.24l1.35.5a.4.4 0 010 .75l-1.35.5a.4.4 0 00-.24.24l-.5 1.35a.4.4 0 01-.75 0l-.5-1.35a.4.4 0 00-.24-.24l-1.35-.5a.4.4 0 010-.75l1.35-.5a.4.4 0 00.24-.24l.5-1.35z"/>
            </svg>
            """
        case .opendesign:
            // OpenDesign's mark (a speech-bubble ring with a cursor), drawn
            // white on a near-black badge. The source ships `currentColor`, so
            // the fill is explicit, and its native coordinates sit inside a
            // padded viewBox rather than a `<g transform>`.
            return """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="71.587 72.374 442.258 442.258" width="24" height="24" fill="none">
              <rect x="71.587" y="72.374" width="442.258" height="442.258" rx="84" fill="#111114"/>
              <path fill="#FFFFFF" fill-rule="evenodd" d="M292.716 112.374C392.751 112.374 473.845 193.468 473.845 293.503C473.845 393.538 392.751 474.632 292.716 474.632H135.685C122.347 474.632 111.587 463.874 111.587 450.536C111.587 410.139 111.587 329.633 111.587 293.503C111.587 193.468 192.681 112.374 292.716 112.374ZM292.716 148.6C212.689 148.6 147.813 213.476 147.813 293.504C147.813 373.532 212.689 438.407 292.716 438.407C372.744 438.407 437.619 373.532 437.619 293.504C437.619 213.476 372.744 148.6 292.716 148.6Z"/>
              <path fill="#FFFFFF" d="M281.618 378.232L226.395 232.908C224.608 228.205 229.201 223.594 233.873 225.402L379.265 281.651C385.249 283.966 383.6 292.898 377.189 292.898H292.803V376.155C292.803 382.61 283.91 384.262 281.618 378.232Z"/>
            </svg>
            """
        case .githubRest, .githubGraphql:
            return """
            <svg viewBox="0 0 24 24" width="24" height="24" fill="none" xmlns="http://www.w3.org/2000/svg">
              <rect width="24" height="24" rx="4.5" fill="#24292f"/>
              <path fill="#ffffff" d="M12 .297c-6.63 0-12 5.373-12 12 0 5.303 3.438 9.8 8.205 11.385.6.113.82-.258.82-.577 0-.285-.01-1.04-.015-2.04-3.338.724-4.042-1.61-4.042-1.61C4.422 18.07 3.633 17.7 3.633 17.7c-1.087-.744.084-.729.084-.729 1.205.084 1.838 1.236 1.838 1.236 1.07 1.835 2.809 1.305 3.495.998.108-.776.417-1.305.76-1.605-2.665-.3-5.466-1.332-5.466-5.93 0-1.31.465-2.38 1.235-3.22-.135-.303-.54-1.523.105-3.176 0 0 1.005-.322 3.3 1.23.96-.267 1.98-.399 3-.405 1.02.006 2.04.138 3 .405 2.28-1.552 3.285-1.23 3.285-1.23.645 1.653.24 2.873.12 3.176.765.84 1.23 1.91 1.23 3.22 0 4.61-2.805 5.625-5.475 5.92.42.36.81 1.096.81 2.22 0 1.606-.015 2.896-.015 3.286 0 .315.21.69.825.57C20.565 22.092 24 17.592 24 12.297c0-6.627-5.373-12-12-12"/>
            </svg>
            """
        }
    }
}


/// Official vendor mark with a status badge, or, when a quota is exhausted, a
/// greyscale mark with a red reset-countdown tag.
public struct VendorAvatarView: View {

    let vendorId: VendorIdentifier
    let status: ProviderStatus
    /// Keep the vendor recognisable beneath the exhausted-state overlay.
    let isExhausted: Bool
    let exhaustedReset: String?
    let showsResetOverlay: Bool
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    public init(
        vendorId: VendorIdentifier,
        status: ProviderStatus,
        isExhausted: Bool = false,
        exhaustedReset: String? = nil,
        showsResetOverlay: Bool = false,
        size: CGFloat = 32
    ) {
        self.vendorId = vendorId
        self.status = status
        self.isExhausted = isExhausted
        self.exhaustedReset = exhaustedReset
        self.showsResetOverlay = showsResetOverlay
        self.size = size
    }

    @ViewBuilder
    private var mark: some View {
        if vendorId == .antigravityClaude {
            ZStack {
                logo(for: .claude).clipShape(DiagonalLogoHalf(upper: true))
                logo(for: .gemini).clipShape(DiagonalLogoHalf(upper: false))
                Path { path in
                    path.move(to: CGPoint(x: 0, y: size))
                    path.addLine(to: CGPoint(x: size, y: 0))
                }
                .stroke(Theme.onSurface, lineWidth: 1)
            }
            .frame(width: size, height: size)
        } else {
            logo(for: vendorId)
        }
    }

    /// The exhausted treatment shows the logo in greyscale.
    private var isGreyscale: Bool {
        Self.logoTreatment(for: Self.overlay(status: status, isExhausted: isExhausted,
            exhaustedReset: exhaustedReset, showsResetOverlay: showsResetOverlay)).saturation == 0
    }

    @ViewBuilder
    private func logo(for vendor: VendorIdentifier) -> some View {
        if let nsImg = VendorSVGLogo.nsImage(for: vendor) {
            Image(nsImage: isGreyscale ? (Self.greyscale(nsImg, size: size) ?? nsImg) : nsImg)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.23))
        } else {
            RoundedRectangle(cornerRadius: size * 0.23)
                .fill(isGreyscale ? Theme.outline
                      : Color(hexString: vendor.accentColorHex) ?? Theme.primary)
                .frame(width: size, height: size)
        }
    }

    /// The logo with its colour removed, alpha kept. Done on the image rather
    /// than with SwiftUI's `.saturation`, which an offscreen capture of the
    /// view (the render tests, a snapshot of the popover) does not apply.
    nonisolated static func greyscale(_ image: NSImage, size: CGFloat) -> NSImage? {
        let pixels = max(size, 24) * 4
        var rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let filter = CIFilter(name: "CIColorControls") else { return nil }
        filter.setValue(CIImage(cgImage: cg), forKey: kCIInputImageKey)
        filter.setValue(0, forKey: kCIInputSaturationKey)
        guard let output = filter.outputImage,
              let rendered = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: rendered, size: image.size)
    }

    /// What the avatar draws over the logo.
    enum Overlay: Equatable {
        /// The logo alone.
        case none
        /// Existing inspector and widget treatment.
        case struckThrough
        /// The logo in greyscale, with a top-left capsule
        /// carrying the published countdown, or a blocked glyph when the
        /// vendor supplied no reset date.
        case exhausted(reset: String?)
        /// A `StatusIndicatorDot` in the corner.
        case badge(symbol: String, tint: Color)

        static let exhaustedSymbol = "nosign"
        /// The spent red, shared with the exhausted bars and countdown text.
        static let exhaustedTint = Theme.errorBold
        static let strikeSymbol = "xmark"
        static let strikeTint = Theme.errorBold
    }

    /// Geometry of the exhausted treatment. The logo stays legible in
    /// greyscale; the countdown capsule carries the state. The red ring around
    /// the logo was removed (owner, 2 Dec 2026): the row's rail, its striped
    /// bars and the tag already say "spent", and a ring on every spent row
    /// made the list read as a wall of red outlines.
    enum ExhaustedStyle {
        static let logoSaturation: Double = 0
        static let logoOpacity: Double = 0.55
        /// A grey logo at 55% on a near-white row was barely identifiable
        /// under its tag (review of 2 Dec 2026); light mode keeps more of it.
        static let logoOpacityLight: Double = 0.75
        /// Top-left, clear of the name column to the right.
        static let badgeOffset = CGSize(width: -10, height: -7)
        static let badgeFontSize: CGFloat = 9.5
        static let badgeBorderWidth: CGFloat = 1.5
        static let badgeTextColor = Color.white
        static let badgeBackground = Theme.errorBadge
        static let badgeBorderColor = Theme.card
    }

    /// Opacity and saturation of the logo itself for each overlay.
    nonisolated static func logoTreatment(for overlay: Overlay) -> (opacity: Double, saturation: Double) {
        switch overlay {
        case .exhausted: (ExhaustedStyle.logoOpacity, ExhaustedStyle.logoSaturation)
        case .struckThrough: (0.40, 1)
        case .none, .badge: (1, 1)
        }
    }

    /// The exhausted overlay replaces the dot. Beyond that, the
    /// badge only appears for a status that is *wrong* — a healthy avatar gets
    /// no redundant checkmark. Settings' legend reads this, so it cannot
    /// describe a mark the avatar does not draw.
    nonisolated static func overlay(status: ProviderStatus, isExhausted: Bool,
                                   exhaustedReset: String? = nil, showsResetOverlay: Bool = false) -> Overlay {
        if isExhausted {
            return showsResetOverlay ? .exhausted(reset: exhaustedReset) : .struckThrough
        }
        guard StatusIndicatorDot.shouldShowIndicator(for: status) else { return .none }
        return .badge(symbol: StatusIndicatorDot.symbol(for: status),
                      tint: StatusIndicatorDot.tint(for: status))
    }

    public var body: some View {
        let overlay = Self.overlay(status: status, isExhausted: isExhausted,
                                   exhaustedReset: exhaustedReset, showsResetOverlay: showsResetOverlay)
        let treatment = Self.logoTreatment(for: overlay)
        let isExhaustedOverlay: Bool = if case .exhausted = overlay { true } else { false }
        ZStack(alignment: .topTrailing) {
            ZStack {
                // Greyscale, not faded out: the vendor stays recognisable.
                mark
                    .opacity(isExhaustedOverlay && colorScheme == .light
                             ? ExhaustedStyle.logoOpacityLight : treatment.opacity)

                if overlay == .struckThrough {
                    Image(systemName: Overlay.strikeSymbol)
                        .font(.system(size: size * 0.78, weight: .heavy))
                        .foregroundStyle(Overlay.strikeTint)
                }
            }
            .frame(width: size, height: size)
            // Drawn outside the square, so it never shifts the avatar's frame
            // and the grouped-workspace connector keeps its alignment.
            .overlay(alignment: .topLeading) {
                if case .exhausted(let reset) = overlay {
                    exhaustedBadge(reset: reset)
                        .fixedSize()
                        // `offset` moves the drawing without moving layout, so
                        // the tag hangs off the corner and the frame stays 28pt.
                        .offset(x: ExhaustedStyle.badgeOffset.width * min(1, size / 28),
                                y: ExhaustedStyle.badgeOffset.height * min(1, size / 28))
                }
            }

            // Size the badge from the avatar and tuck it toward the inside so
            // it never hangs off the corner.
            if case .badge = overlay {
                StatusIndicatorDot(status: status, size: size)
                    .offset(x: -size * 0.08, y: size * 0.08)
            }
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private func exhaustedBadge(reset: String?) -> some View {
        Group {
            if let reset {
                Text(reset)
                    .font(.system(size: ExhaustedStyle.badgeFontSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
            } else {
                Image(systemName: Overlay.exhaustedSymbol)
                    .font(.system(size: ExhaustedStyle.badgeFontSize, weight: .bold))
            }
        }
        .foregroundStyle(ExhaustedStyle.badgeTextColor)
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(Capsule().fill(ExhaustedStyle.badgeBackground))
        .overlay(Capsule().strokeBorder(ExhaustedStyle.badgeBorderColor, lineWidth: ExhaustedStyle.badgeBorderWidth))
    }
}

private struct DiagonalLogoHalf: Shape {
    let upper: Bool

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: upper ? CGPoint(x: rect.minX, y: rect.minY) : CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.closeSubpath()
        }
    }
}

