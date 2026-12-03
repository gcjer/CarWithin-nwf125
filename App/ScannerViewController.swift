import UIKit

/// 「扫描车机」页：对当前 Wi-Fi 所在的 /24 网段找开着 PXC 端口的设备。
///
/// 适用于车机 IP 不是网关地址、靠推断猜不到的情况。发现后可以一键把 IP 填进输出设置。
final class ScannerViewController: UIViewController {

    private let scanner = DashboardScanner()
    private var hits: [DashboardScanner.Hit] = []

    private let infoLabel = UILabel()
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let statusLabel = UILabel()
    private let scanButton = UIButton(type: .system)
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = CWL("扫描车机")
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never

        buildHeader()
        buildTable()
        refreshInfo()
    }

    private func buildHeader() {
        infoLabel.font = .preferredFont(forTextStyle: .footnote)
        infoLabel.textColor = .secondaryLabel
        infoLabel.numberOfLines = 0
        infoLabel.adjustsFontForContentSizeCategory = true

        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.numberOfLines = 0
        statusLabel.adjustsFontForContentSizeCategory = true

        progressBar.progress = 0

        scanButton.configuration = .filled()
        scanButton.configuration?.cornerStyle = .large
        scanButton.configuration?.image = UIImage(systemName: "antenna.radiowaves.left.and.right")
        scanButton.configuration?.imagePadding = 8
        scanButton.setTitle(CWL("开始扫描"), for: .normal)
        scanButton.addTarget(self, action: #selector(toggleScan), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [infoLabel, statusLabel, progressBar, scanButton])
        stack.axis = .vertical
        stack.spacing = 12
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20)

        let header = UIView()
        header.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: header.topAnchor),
            stack.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: header.bottomAnchor)
        ])
        header.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: 200)
        header.layoutIfNeeded()
        tableView.tableHeaderView = header
    }

    private func buildTable() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func refreshInfo() {
        guard let local = ReceiverConfiguration.localIPv4Addresses().first,
              let prefix = DashboardScanner.subnetPrefix(of: local) else {
            infoLabel.text = CWL("未连接到 Wi-Fi。请先让 iPhone 加入车机的 Wi-Fi 热点。")
            scanButton.isEnabled = false
            return
        }
        scanButton.isEnabled = true
        infoLabel.text = CWL("本机 {1}，将扫描 {2}.2 ~ {2}.254 的 PXC 端口（10930 / 10922 / 10921 / 10920）。\n扫描只建立 TCP 连接，不会改动车机。",
                             [local, prefix, prefix])
    }

    @objc private func toggleScan() {
        if scanButton.title(for: .normal) == CWL("停止扫描") {
            scanner.cancel()
            scanButton.setTitle(CWL("开始扫描"), for: .normal)
            statusLabel.text = CWL("已停止。")
            return
        }
        guard let local = ReceiverConfiguration.localIPv4Addresses().first,
              let prefix = DashboardScanner.subnetPrefix(of: local) else { return }

        hits = []
        tableView.reloadData()
        progressBar.progress = 0
        scanButton.setTitle(CWL("停止扫描"), for: .normal)
        statusLabel.text = CWL("扫描中…")

        scanner.scan(prefix: prefix, localIP: local,
                     progress: { [weak self] done, total in
                         guard let self else { return }
                         self.progressBar.setProgress(Float(done) / Float(total), animated: false)
                         self.statusLabel.text = CWL("已扫描 {1}/{2}，发现 {3} 台设备",
                                                     ["\(done)", "\(total)", "\(self.hits.count)"])
                     },
                     hit: { [weak self] entry in
                         guard let self else { return }
                         self.hits.append(entry)
                         self.tableView.reloadData()
                     },
                     completion: { [weak self] all in
                         guard let self else { return }
                         self.hits = all
                         self.tableView.reloadData()
                         self.scanButton.setTitle(CWL("开始扫描"), for: .normal)
                         self.progressBar.setProgress(1, animated: true)
                         let confirmed = all.filter { $0.pxcConfirmed }
                         if all.isEmpty {
                             self.statusLabel.text = CWL("没有发现。确认车机已开机、iPhone 连的是车机 Wi-Fi，并且车机上的投屏页面已打开。")
                         } else if confirmed.isEmpty {
                             self.statusLabel.text = CWL("发现 {1} 台设备，但都没有回应 PXC 探针。车机可能没在投屏等待状态，或协议与本分支不同。", ["\(all.count)"])
                         } else {
                             self.statusLabel.text = CWL("扫描完成：{1} 台车机（PXC 已确认），共 {2} 台设备。点一项可复制 IP。",
                                                         ["\(confirmed.count)", "\(all.count)"])
                         }
                     })
    }
}

extension ScannerViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { hits.count }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        hits.isEmpty ? nil : CWL("发现的设备")
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        let entry = hits[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = entry.ip
        config.secondaryText = entry.pxcConfirmed
            ? CWL("车机（PXC 已确认）· 端口 {1}", [entry.summary])
            : CWL("端口开放，未回应 PXC 探针 · {1}", [entry.summary])
        config.image = UIImage(systemName: entry.pxcConfirmed ? "motorcycle.fill" : "network")
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let entry = hits[indexPath.row]
        UIPasteboard.general.string = entry.ip
        let alert = UIAlertController(
            title: entry.ip,
            message: CWL("端口 {1}\n\nIP 已复制。到「设置 → 输出设置」把「仪表 IP 地址」填成这个地址即可。",
                         [entry.summary]),
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: CWL("好"), style: .default))
        present(alert, animated: true)
    }
}
