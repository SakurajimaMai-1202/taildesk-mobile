import UIKit

enum AppInfo {
    static let license = "AGPL-3.0-only"

    /// 例如「1.0 (1)」；讀不到時是「—」
    static var versionText: String {
        let info: [String: Any] = Bundle.main.infoDictionary ?? [:]
        let short: String? = info["CFBundleShortVersionString"] as? String
        let build: String? = info["CFBundleVersion"] as? String
        if let short = short, let build = build {
            return "\(short) (\(build))"
        }
        return short ?? build ?? "—"
    }
}

/// 設定頁（從連線頁以 sheet 的方式叫出來）。只有操作手感的選項，改了馬上生效。
final class SettingsViewController: UIViewController {
    private let settings = AppSettings.shared
    private let speedControl = UISegmentedControl(items: PointerSpeed.allCases.map { $0.title })
    private let scrollControl = UISegmentedControl(items: [L("scroll_natural"), L("scroll_reverse")])
    private let hapticsSwitch = UISwitch()
    private let keepAwakeSwitch = UISwitch()

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = Theme.Color.bg

        let titleLabel = Theme.makeLabel(L("settings"), font: UIFont.systemFont(ofSize: 22, weight: .semibold), color: Theme.Color.textPrimary)
        let doneButton = Theme.makeQuietButton(title: L("done"))
        doneButton.setTitleColor(Theme.Color.accent, for: .normal)
        doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        doneButton.setContentHuggingPriority(.required, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [titleLabel, doneButton])
        header.axis = .horizontal
        header.alignment = .center

        style(speedControl)
        style(scrollControl)
        speedControl.selectedSegmentIndex = settings.pointerSpeed.rawValue
        scrollControl.selectedSegmentIndex = settings.reverseScroll ? 1 : 0
        speedControl.addTarget(self, action: #selector(speedChanged), for: .valueChanged)
        scrollControl.addTarget(self, action: #selector(scrollChanged), for: .valueChanged)

        hapticsSwitch.onTintColor = Theme.Color.accent
        keepAwakeSwitch.onTintColor = Theme.Color.accent
        hapticsSwitch.isOn = settings.hapticsEnabled
        keepAwakeSwitch.isOn = settings.keepScreenOn
        hapticsSwitch.addTarget(self, action: #selector(hapticsChanged), for: .valueChanged)
        keepAwakeSwitch.addTarget(self, action: #selector(keepAwakeChanged), for: .valueChanged)

        let pointerCard = card([
            stackedRow(title: L("settings_pointer_speed"), detail: L("settings_pointer_speed_detail"), control: speedControl),
            divider(),
            stackedRow(title: L("settings_scroll_direction"), detail: L("settings_scroll_direction_detail"), control: scrollControl),
        ])
        let feelCard = card([
            inlineRow(title: L("settings_haptics"), detail: L("settings_haptics_detail"), accessory: hapticsSwitch),
            divider(),
            inlineRow(title: L("settings_keep_screen_on"), detail: L("settings_keep_screen_on_detail"), accessory: keepAwakeSwitch),
        ])
        let aboutCard = card([
            inlineRow(title: L("about_version"), detail: nil, accessory: valueLabel(AppInfo.versionText)),
            divider(),
            inlineRow(title: L("about_licence"), detail: nil, accessory: valueLabel(AppInfo.license)),
        ])

        let content = UIStackView(arrangedSubviews: [
            header,
            sectionLabel(L("settings_section_pointer")),
            pointerCard,
            sectionLabel(L("settings_section_feel")),
            feelCard,
            sectionLabel(L("settings_about")),
            aboutCard,
        ])
        content.axis = .vertical
        content.spacing = 8
        content.setCustomSpacing(16, after: header)
        content.setCustomSpacing(20, after: pointerCard)
        content.setCustomSpacing(20, after: feelCard)
        content.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(content)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            content.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: Theme.Space.page),
            content.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -Theme.Space.page),
            scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        ])
    }

    // MARK: 元件

    private func style(_ control: UISegmentedControl) {
        control.backgroundColor = Theme.Color.surfaceHigh
        control.selectedSegmentTintColor = Theme.Color.accent
        control.setTitleTextAttributes(
            [.foregroundColor: Theme.Color.textSecondary, .font: UIFont.systemFont(ofSize: 14, weight: .medium)],
            for: .normal
        )
        control.setTitleTextAttributes(
            [.foregroundColor: Theme.Color.onAccent, .font: UIFont.systemFont(ofSize: 14, weight: .semibold)],
            for: .selected
        )
        control.heightAnchor.constraint(equalToConstant: 36).isActive = true
    }

    private func sectionLabel(_ text: String) -> UIView {
        let label = Theme.makeLabel(text, font: Theme.Font.section, color: Theme.Color.textSecondary)
        let holder = UIView()
        label.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: holder.topAnchor),
            label.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -4),
        ])
        return holder
    }

    private func valueLabel(_ text: String) -> UILabel {
        let label = Theme.makeLabel(text, font: Theme.Font.body, color: Theme.Color.textSecondary)
        label.textAlignment = .right
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }

    private func textColumn(title: String, detail: String?) -> UIStackView {
        let column = UIStackView()
        column.axis = .vertical
        column.spacing = 2
        column.addArrangedSubview(Theme.makeLabel(title, font: Theme.Font.body, color: Theme.Color.textPrimary))
        if let detail = detail {
            column.addArrangedSubview(
                Theme.makeLabel(detail, font: Theme.Font.caption, color: Theme.Color.textTertiary, lines: 0)
            )
        }
        return column
    }

    /// 標題在上、控制項在下的一列
    private func stackedRow(title: String, detail: String?, control: UIView) -> UIView {
        let row = UIStackView(arrangedSubviews: [textColumn(title: title, detail: detail), control])
        row.axis = .vertical
        row.spacing = 12
        row.isLayoutMarginsRelativeArrangement = true
        row.layoutMargins = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        return row
    }

    /// 標題在左、開關或數值在右的一列
    private func inlineRow(title: String, detail: String?, accessory: UIView) -> UIView {
        accessory.setContentHuggingPriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [textColumn(title: title, detail: detail), accessory])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.isLayoutMarginsRelativeArrangement = true
        row.layoutMargins = UIEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        return row
    }

    private func divider() -> UIView {
        let line = UIView()
        line.backgroundColor = Theme.Color.stroke
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }

    private func card(_ rows: [UIView]) -> UIView {
        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        let holder = UIView()
        Theme.styleCard(holder)
        holder.clipsToBounds = true
        holder.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: holder.topAnchor),
            stack.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
        ])
        return holder
    }

    // MARK: 動作

    @objc private func doneTapped() {
        dismiss(animated: true, completion: nil)
    }

    @objc private func speedChanged() {
        settings.pointerSpeed = PointerSpeed(rawValue: speedControl.selectedSegmentIndex) ?? .standard
    }

    @objc private func scrollChanged() {
        settings.reverseScroll = scrollControl.selectedSegmentIndex == 1
    }

    @objc private func hapticsChanged() {
        settings.hapticsEnabled = hapticsSwitch.isOn
    }

    @objc private func keepAwakeChanged() {
        settings.keepScreenOn = keepAwakeSwitch.isOn
    }
}
