import UIKit
import UniformTypeIdentifiers

/// The "Clip Studio" choice in the Photos share sheet: copies the videos/photos for the app,
/// then opens Clip Studio on the Clips tab.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let card = UIView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let label = UILabel()
    private let doneButton = UIButton(type: .system)
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.35)

        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 18
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        label.text = "Adding to Clip Studio…"
        label.font = .preferredFont(forTextStyle: .headline)
        label.textAlignment = .center
        label.numberOfLines = 0

        doneButton.setTitle("Done", for: .normal)
        doneButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        doneButton.isHidden = true
        doneButton.addTarget(self, action: #selector(done), for: .touchUpInside)

        spinner.startAnimating()
        let stack = UIStackView(arrangedSubviews: [spinner, label, doneButton])
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 280),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        Task { await importAll() }
    }

    private func importAll() async {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        ShareInbox.reset()
        var count = 0
        for p in providers.prefix(10) {
            let type: UTType
            if p.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                type = .movie
            } else if p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                type = .image
            } else {
                continue
            }
            if (try? await copy(p, type: type, index: count)) != nil { count += 1 }
        }
        guard count > 0 else {
            finish("Couldn't add that. If it's in iCloud, open it in Photos once so it downloads, then try again.")
            return
        }
        if openApp(URL(string: "clipstudio://import")!) {
            label.text = "Opening Clip Studio…"
            try? await Task.sleep(for: .milliseconds(400))
            extensionContext?.completeRequest(returningItems: nil)
        } else {
            finish("Added. Open Clip Studio to choose how to make the post.")
        }
    }

    private func finish(_ message: String) {
        spinner.stopAnimating()
        spinner.isHidden = true
        label.text = message
        label.font = .preferredFont(forTextStyle: .body)
        doneButton.isHidden = false
    }

    @objc private func done() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// Copies one shared file into the App Group inbox. The file Photos hands over is temporary,
    /// so the copy has to happen inside the callback.
    private func copy(_ provider: NSItemProvider, type: UTType, index: Int) async throws -> URL {
        guard let folder = ShareInbox.folder else { throw CocoaError(.fileNoSuchFile) }
        return try await withCheckedThrowingContinuation { cont in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                guard let url else {
                    cont.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                    return
                }
                let ext = url.pathExtension.isEmpty ? (type == .movie ? "mov" : "jpg") : url.pathExtension
                let dest = folder.appendingPathComponent(String(format: "%03d-", index) + UUID().uuidString + "." + ext)
                do {
                    try FileManager.default.copyItem(at: url, to: dest)
                    cont.resume(returning: dest)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// Share extensions can't open apps directly; this asks the system through the responder chain.
    private func openApp(_ url: URL) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let r = responder {
            if let app = r as? UIApplication, app.responds(to: selector) {
                typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let open = unsafeBitCast(app.method(for: selector), to: Open.self)
                open(app, selector, url as NSURL, NSDictionary(), nil)
                return true
            }
            responder = r.next
        }
        return false
    }
}
