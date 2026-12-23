import NodePulseCore
import SwiftUI

extension View {
    /// Asks before deleting `node`; the binding is cleared when the alert closes.
    func nodeDeletionAlert(node: Binding<NodeConfig?>, onDelete: @escaping (NodeConfig) -> Void) -> some View {
        alert(
            "删除“\(node.wrappedValue?.name ?? "")”？",
            isPresented: Binding(
                get: { node.wrappedValue != nil },
                set: { if !$0 { node.wrappedValue = nil } }
            ),
            presenting: node.wrappedValue
        ) { target in
            Button("删除", role: .destructive) { onDelete(target) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("节点配置和已保存的 Token 会一并删除，无法撤销。远端 Agent 不受影响。")
        }
    }
}
