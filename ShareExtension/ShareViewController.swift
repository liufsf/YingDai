import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let titleField = UITextField()
    private let sourceView = UITextView()
    private let statusLabel = UILabel()
    private var loaded = false
    private var busy = false
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.04, green: 0.07, blue: 0.12, alpha: 1)
        overrideUserInterfaceStyle = .dark
        let heading = UILabel()
        heading.text = "收进影袋"
        heading.font = .boldSystemFont(ofSize: 28)
        titleField.placeholder = "输入或修改片名（可稍后核对）"
        titleField.borderStyle = .roundedRect
        sourceView.backgroundColor = .secondarySystemBackground
        sourceView.layer.cornerRadius = 12
        sourceView.font = .systemFont(ofSize: 15)
        sourceView.isEditable = false
        statusLabel.text = "正在读取分享内容…"
        statusLabel.numberOfLines = 0
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textColor = .secondaryLabel
        let save = UIButton(type: .system)
        save.setTitle("保存到影袋", for: .normal)
        save.titleLabel?.font = .boldSystemFont(ofSize: 17)
        save.addTarget(self, action: #selector(saveDraft), for: .touchUpInside)
        let cancel = UIButton(type: .system)
        cancel.setTitle("取消", for: .normal)
        cancel.addTarget(self, action: #selector(cancelShare), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [heading, titleField, sourceView, statusLabel, save, cancel])
        stack.axis = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
            sourceView.heightAnchor.constraint(equalToConstant: 120),
            titleField.heightAnchor.constraint(equalToConstant: 44)
        ])
        loadSharedContent()
    }
    private func loadSharedContent() {
        let inputs = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let candidates = inputs.flatMap { $0.attachments ?? [] }
        guard let provider = candidates.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) || $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) }) else {
            statusLabel.text = "暂不支持此内容，请分享网页链接或文本片名。"
            return
        }
        let type = provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) ? UTType.url.identifier : UTType.plainText.identifier
        provider.loadItem(forTypeIdentifier: type, options: nil) { [weak self] item, error in
            let text: String
            if let url = item as? URL { text = url.absoluteString }
            else if let value = item as? String { text = value }
            else { text = "" }
            DispatchQueue.main.async {
                guard let self else { return }
                if error != nil || text.isEmpty {
                    self.statusLabel.text = "读取失败，请返回重试。"
                    return
                }
                self.sourceView.text = String(text.prefix(8000))
                let supplied = inputs.first?.attributedContentText?.string ?? ""
                if !supplied.isEmpty { self.titleField.text = String(supplied.prefix(200)) }
                else if type == UTType.plainText.identifier { self.titleField.text = String(text.prefix(200)) }
                // Do not fetch arbitrary shared URLs (privacy and SSRF).
                self.loaded = true
                self.statusLabel.text = "确认片名后保存。下次打开影袋会自动导入；不会自动搜索或下载。"
            }
        }
    }
    @objc private func saveDraft() {
        guard loaded, !busy else { return }
        let title = (titleField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { statusLabel.text = "请先填写片名，第一版不会自动抓取网页标题。"; return }
        guard title.count <= 500 else { statusLabel.text = "片名过长，请精简到 500 字以内。"; return }
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.best.liu.yingdai") else {
            statusLabel.text = "分享权限未配置。请使用带 App Groups 描述文件签名的版本。"
            return
        }
        busy = true
        do {
            let inbox = container.appendingPathComponent("Inbox", isDirectory: true)
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            let draft = Draft(title: title, source: sourceView.text ?? "")
            let file = inbox.appendingPathComponent(UUID().uuidString + ".json")
            try JSONEncoder().encode(draft).write(to: file, options: [.atomic, .completeFileProtection])
            extensionContext?.completeRequest(returningItems: nil)
        } catch { busy = false; statusLabel.text = "保存失败：\(error.localizedDescription)" }
    }
    @objc private func cancelShare() {
        extensionContext?.cancelRequest(withError: NSError(domain: "YingDai.Share", code: NSUserCancelledError))
    }
    private struct Draft: Codable { let title: String; let source: String }
}
