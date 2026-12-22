import SwiftUI
import UIKit

/// Used by the same bounded receipt scanner compiled into the containing app.
enum AppLocalization {
    static func string(_ key: String) -> String { NSLocalizedString(key, comment: "") }
}

@MainActor
final class ShareViewController: UIViewController {
    private var host: UIHostingController<PaymentShareCard>?
    private var work: Task<Void, Never>?
    private var finished = false
    private var saving = false
    private let shield = UIView()

    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = CGSize(width: 400, height: 460)
        display(.loading)
        shield.backgroundColor = .systemBackground
        shield.isHidden = true
        shield.autoresizingMask = [.flexibleHeight, .flexibleWidth]
        shield.frame = view.bounds
        view.addSubview(shield)
        NotificationCenter.default.addObserver(self, selector: #selector(conceal),
            name: .NSExtensionHostWillResignActive, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reveal),
            name: .NSExtensionHostDidBecomeActive, object: nil)
        let inputs = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = inputs.flatMap { $0.attachments ?? [] }
        work = Task { [weak self] in
            do {
                let item = try await PaymentShareReader.read(providers)
                guard !Task.isCancelled else { return }
                self?.display(.ready(item))
            } catch {
                self?.display(.failed((error as? SharedPayment.Problem) ?? .unsupported))
            }
        }
    }

    @objc private func conceal() { shield.isHidden = false }
    @objc private func reveal() { shield.isHidden = true }

    private func display(_ phase: PaymentShareCard.Phase) {
        guard !finished else { return }
        let card = PaymentShareCard(
            phase: phase, busy: saving, save: { [weak self] in self?.save($0) },
            close: { [weak self] in self?.cancel() }
        )
        if let host {
            host.rootView = card
            return
        }
        let child = UIHostingController(rootView: card)
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
        host = child
    }

    private func save(_ payment: SharedPayment) {
        guard !finished, !saving else { return }
        saving = true
        display(.ready(payment))
        work = Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try PaymentDrop.shared().submit(payment)
                }.value
                guard let self else { return }
                finished = true
                extensionContext?.completeRequest(returningItems: nil)
            } catch {
                self?.saving = false
                self?.display(.failed((error as? SharedPayment.Problem) ?? .unavailable))
            }
        }
    }

    private func cancel() {
        guard !finished, !saving else { return }
        finished = true
        work?.cancel()
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }
}
