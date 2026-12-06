import Foundation

/// What the App Store page copies for an AI agent on the person's computer (Claude Code, Codex…): it walks them
/// through making an individual App Store Connect key, then hands the key to this phone as a QR code of a
/// `snuffle://asc-key` link that the Camera opens in Snuffle (`KeyFile(link:)`). The key goes from the computer's
/// screen to the phone and nowhere else, and the script reads the file itself so the key stays out of the agent's
/// conversation.
///
/// Written in English for the agent, which answers in the app's language. The QR script was checked on macOS:
/// `osascript` and CoreImage come with every Mac, so nothing is installed.
nonisolated enum AgentKeyPrompt {
    static let scheme = "snuffle"
    static let host = "asc-key"

    /// The prompt, asking the agent to talk in the app's current language.
    static var text: String {
        let code = Bundle.main.preferredLocalizations.first ?? "en"
        let language = Locale(identifier: "en").localizedString(forIdentifier: code) ?? "English"
        return text(language: language)
    }

    static func text(language: String) -> String {
        """
        Help me connect App Store Connect to Snuffle, my iPhone app for App Store reviews. It needs an individual \
        App Store Connect API key, which only I can create while signed in, so guide me. I'm not technical: do \
        everything you can on this computer yourself, give me one short step at a time, and talk to me in \(language).

        1. Open https://appstoreconnect.apple.com in my browser and let me sign in. Never ask for or type my \
        password or verification codes. If you can control the browser, do the clicks below yourself once I'm in.
        2. Click my name at the top right → Edit Profile → Individual API Key → Generate API Key, then Download. \
        Apple allows the download only once. If there is no Individual API Key section, the team's Account Holder \
        may first need to request API access under Users and Access → Integrations: tell me so and stop.
        3. Find the downloaded AuthKey_<KEY ID>.p8 (usually in Downloads). It is a private key: never print it, \
        read it into this chat, upload it or use an online service. Only local scripts touch it.
        4. Hand it to my iPhone as a QR code of \(scheme)://\(host)?id=<KEY ID>&p8=<the base64 between the BEGIN \
        and END lines, without line breaks, percent-encoded>. On a Mac this needs nothing installed: save the \
        script below as snuffle-qr.js, run `osascript -l JavaScript snuffle-qr.js <path to .p8> <output .png>`, \
        and open the PNG large on screen. Elsewhere, make the QR with a local library.
        5. Tell me: on the iPhone, open the Camera, point it at the code and tap Snuffle. If that doesn't work on \
        a Mac, AirDrop the .p8 to my iPhone and choose Snuffle to open it.
        6. Once Snuffle shows my apps, delete the PNG and the script. Tell me where the .p8 is and that Apple won't \
        let me download it again; Snuffle keeps its own copy only on my phone.

        ```js
        ObjC.import('Foundation'); ObjC.import('CoreImage'); ObjC.import('AppKit');
        function run(argv) {
          var text = ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null));
          var id = argv[0].split('/').pop().replace(/^AuthKey_/, '').replace(/\\.p8$/, '');
          var body = text.replace(/-----[^-]+-----/g, '').replace(/\\s+/g, '');
          var link = '\(scheme)://\(host)?id=' + encodeURIComponent(id) + '&p8=' + encodeURIComponent(body);
          var qr = $.CIFilter.filterWithName('CIQRCodeGenerator');
          qr.setValueForKey($(link).dataUsingEncoding($.NSUTF8StringEncoding), 'inputMessage');
          qr.setValueForKey($('M'), 'inputCorrectionLevel');
          var image = qr.outputImage.imageByApplyingTransform($.CGAffineTransformMakeScale(16, 16));
          var png = $.NSBitmapImageRep.alloc.initWithCIImage(image).representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $());
          png.writeToFileAtomically(argv[1], true);
        }
        ```
        """
    }
}
