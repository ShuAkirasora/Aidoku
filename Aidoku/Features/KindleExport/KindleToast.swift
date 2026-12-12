//
//  KindleToast.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — a small banner at the bottom of the window that confirms an action
//  without interrupting (sending runs in the background).
//

import UIKit

@MainActor
enum KindleToast {
    private static weak var current: UIView?

    static func show(_ message: String, duration: TimeInterval = 2.5) {
        guard let window = UIApplication.shared.firstKeyWindow else { return }
        current?.removeFromSuperview()

        let label = UILabel()
        label.text = message
        label.numberOfLines = 3
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.translatesAutoresizingMaskIntoConstraints = false

        let container = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        container.layer.cornerRadius = 14
        container.layer.cornerCurve = .continuous
        container.clipsToBounds = true
        container.translatesAutoresizingMaskIntoConstraints = false
        container.isUserInteractionEnabled = false
        container.accessibilityLabel = message
        container.contentView.addSubview(label)
        window.addSubview(container)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.contentView.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: container.contentView.bottomAnchor, constant: -10),
            label.leadingAnchor.constraint(equalTo: container.contentView.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: container.contentView.trailingAnchor, constant: -16),
            container.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            container.widthAnchor.constraint(lessThanOrEqualTo: window.widthAnchor, constant: -40),
            container.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -64)
        ])
        current = container
        UIAccessibility.post(notification: .announcement, argument: message)

        container.alpha = 0
        UIView.animate(withDuration: 0.2) {
            container.alpha = 1
        }
        UIView.animate(withDuration: 0.3, delay: duration, options: [.beginFromCurrentState]) {
            container.alpha = 0
        } completion: { _ in
            container.removeFromSuperview()
        }
    }
}
