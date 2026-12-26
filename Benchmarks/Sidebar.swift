// Build with run.sh. This executable never orders either window on screen.
import AppKit
import SwiftUI

private let bounds = NSRect(x: 0, y: 0, width: 340, height: 660)
private let height: CGFloat = 60
private struct Chat: Identifiable, Equatable {
    let id: Int
    let name: String
    let preview: String
}

@MainActor private final class Observations {
    private var ids = Set<Int>()
    func record(_ chat: Chat) { ids.insert(chat.id) }
    func check(_ chats: [Chat]) {
        // Fail instead of timing an empty view or a still-deferred data change.
        let missing = chats.prefix(9).map(\.id).filter { !ids.contains($0) }
        guard missing.isEmpty else { fatalError("Rows not laid out: \(missing), visited \(ids.count)") }
        ids.removeAll(keepingCapacity: true)
    }
}

@MainActor private protocol Sidebar: AnyObject {
    var view: NSView { get }
    init(_ rows: [Chat], observations: Observations)
    func replace(_ rows: [Chat])
}

private final class Cell: NSTableCellView {
    let name = NSTextField(labelWithString: "")
    let preview = NSTextField(labelWithString: "")
    override init(frame: NSRect) {
        super.init(frame: frame)
        name.font = .systemFont(ofSize: 14, weight: .semibold)
        preview.font = .systemFont(ofSize: 13)
        preview.textColor = .secondaryLabelColor
        for (i, label) in [name, preview].enumerated() {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.frame = NSRect(x: 10, y: i == 0 ? 30 : 10, width: 300, height: 20)
            addSubview(label)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor private final class Table: NSObject, Sidebar, NSTableViewDelegate, NSTableViewDataSource {
    let table = NSTableView(frame: bounds)
    let scroll = NSScrollView(frame: bounds)
    var view: NSView { scroll }
    var rows: [Chat]
    let observations: Observations
    let identifier = NSUserInterfaceItemIdentifier("chat")

    required init(_ rows: [Chat], observations: Observations) {
        self.rows = rows
        self.observations = observations
        super.init()
        table.headerView = nil
        table.style = .plain
        table.rowHeight = height
        table.intercellSpacing = .zero
        let column = NSTableColumn(identifier: identifier)
        column.width = bounds.width
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        table.reloadData()
    }

    func replace(_ rows: [Chat]) {
        self.rows = rows
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let cell = table.makeView(withIdentifier: identifier, owner: nil) as? Cell ?? Cell(frame: .zero)
        cell.identifier = identifier
        let chat = rows[row]
        cell.name.stringValue = chat.name
        cell.preview.stringValue = chat.preview
        observations.record(chat)
        return cell
    }
}

private struct ChatCell: View {
    let chat: Chat
    let observations: Observations
    var body: some View {
        let _ = observations.record(chat)
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: chat.name).font(.system(size: 14, weight: .semibold))
            Text(verbatim: chat.preview).font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
        .padding(.horizontal, 10)
    }
}

private struct Chats: View {
    let rows: [Chat]
    let observations: Observations
    var body: some View {
        List(rows) { row in
            ChatCell(chat: row, observations: observations)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, height)
    }
}

@MainActor private final class ListHost: Sidebar {
    let host: NSHostingView<Chats>
    let observations: Observations
    var view: NSView { host }
    required init(_ rows: [Chat], observations: Observations) {
        self.observations = observations
        host = NSHostingView(rootView: Chats(rows: rows, observations: observations))
        host.sizingOptions = []
        host.frame = bounds
    }
    func replace(_ rows: [Chat]) {
        host.rootView = Chats(rows: rows, observations: observations)
    }
}

@MainActor private func timed(_ block: () -> Void) -> Double {
    let t0 = DispatchTime.now().uptimeNanoseconds
    block()
    return Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
}

@MainActor private func trial(_ type: Sidebar.Type, rows: [Chat], filtered: [Chat]) -> [Double] {
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    let observations = Observations()
    var sidebar: Sidebar!
    let mount = timed {
        sidebar = type.init(rows, observations: observations)
        window.contentView = sidebar.view
        sidebar.view.layoutSubtreeIfNeeded()
        CATransaction.flush()
    }
    observations.check(rows)
    let filter = timed {
        sidebar.replace(filtered)
        sidebar.view.layoutSubtreeIfNeeded()
        CATransaction.flush()
    }
    observations.check(filtered)
    let restore = timed {
        sidebar.replace(rows)
        sidebar.view.layoutSubtreeIfNeeded()
        CATransaction.flush()
    }
    observations.check(rows)
    window.contentView = nil
    return [mount, filter, restore]
}

@main private enum Benchmark {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let rows = (0..<10000).map { Chat(id: $0, name: "Thread \($0)", preview: "Picking up groceries after work. Need anything?") }
        let filtered = rows.filter { (1000..<3000).contains($0.id) }
        let implementations: [(String, Sidebar.Type)] = [("AppKit", Table.self), ("SwiftUI", ListHost.self)]
        var samples = [[Double]](repeating: [], count: 6)
        for i in 0..<36 {
            for j in [i % 2, 1 - i % 2] {
                let values = autoreleasepool { trial(implementations[j].1, rows: rows, filtered: filtered) }
                if i < 5 { continue }
                for k in 0..<3 { samples[j * 3 + k].append(values[k]) }
            }
        }
        print("Framework   Operation    p50 ms    p95 ms")
        for (i, sample) in samples.enumerated() {
            let sorted = sample.sorted()
            let label = implementations[i/3].0.padding(toLength: 12, withPad: " ", startingAt: 0)
            let operation = ["mount", "filter", "restore"][i % 3].padding(toLength: 10, withPad: " ", startingAt: 0)
            print(label + operation + String(format: "%9.3f %9.3f", sorted[15], sorted[29]))
        }
    }
}
