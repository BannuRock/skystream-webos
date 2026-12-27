/// Graceful fallback for `challenge_browser` on LG webOS TVs.
///
/// Since Android WebView / WKWebView / WebView2 / WebKitGTK aren't available in webOS,
/// bot checks (e.g. Cloudflare) are routed to the paired Phone Companion Tools tab so
/// users can clear them on a real mobile browser and push cookies back over LAN.
library;

class WebOsChallengeRequest {
  const WebOsChallengeRequest({
    required this.url,
    required this.reason,
    required this.phoneHelperUrl,
  });

  final String url;
  final String reason;
  final String? phoneHelperUrl;

  String get userMessage {
    if (phoneHelperUrl != null) {
      return 'This source needs browser verification ($url). '
          'Open Phone Helper ($phoneHelperUrl) → Tools tab to send cookies.';
    }
    return 'This source needs browser verification ($url). '
        'Open Phone Helper (QR code) from Settings to complete verification on your phone.';
  }
}

class WebOsChallengeFallback {
  const WebOsChallengeFallback({this.phoneHelperBaseUrl});

  final String? phoneHelperBaseUrl;

  WebOsChallengeRequest buildFallback(String url, {String reason = 'bot_check'}) =>
      WebOsChallengeRequest(
        url: url,
        reason: reason,
        phoneHelperUrl: phoneHelperBaseUrl,
      );
}
