import WebKit

/// Keeps YouTube's player at full width in a split. A page there is wider
/// than it is tall, so YouTube takes the phone for one held sideways and
/// makes the player 96 points shorter, with black bars beside the video.
/// No phone is this narrow when it really is sideways.
enum YouTubeSplitPlayer {
    static var userScript: WKUserScript {
        WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
    }

    static let source = """
    (() => {
      if (!/(^|\\.)youtube\\.com$/.test(location.hostname)) return;
      const style = document.createElement('style');
      style.textContent = `
        @media (orientation: landscape) and (max-width: 500px) {
          body:not(.page-shorts) .player-container .player-size,
          body:not(.page-shorts) ytm-watch .player-size {
            height: auto !important; max-height: none !important; padding-bottom: 56.25% !important;
          }
        }
      `;
      (document.head || document.documentElement).appendChild(style);
    })();
    """
}
