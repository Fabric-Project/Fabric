//
//  NodeView.swift
//  v
//
//  Created by Anton Marini on 4/27/24.
//

import SwiftUI
import Satin

struct NodeView : View
{
    @Bindable var nodeViewModel: NodeViewModel
    let editingContext: GraphCanvasContext

    var body: some View
    {
        let inlets = nodeViewModel.ports.filter({$0.kind == .Inlet})
        let outlets = nodeViewModel.ports.filter({$0.kind == .Outlet})
        let _ = nodeViewModel.version   // establish the dependency
        
        ZStack(alignment: .topLeading)
        {
            nodeViewModel.isSelected ? Color("NodeBackgroundColorSelected") : Color("NodeBackgroundColor")

            Rectangle()
                .fill( Color.black.gradient )
                .frame(height: NodeViewModel.titleBarHeight)

            VStack(alignment: .leading, spacing: 10) {
                NodeTitleView(nodeViewModel: nodeViewModel)

                ForEach(inlets) { port in
                    NodeInletView(port: port, editingContext: self.editingContext)
                        .id(port.identitySignature)
                }
                Spacer(minLength: 0)
            }
            .frame(width: nodeViewModel.nodeSize.width + NodeInletView.radius, alignment: .leading)

            VStack(alignment: .trailing, spacing: 10) {
                Spacer(minLength: 0)
                    .frame(height: 25)

                ForEach(outlets) { port in
                    NodeOutletView(port: port, editingContext: self.editingContext)
                        .id(port.identitySignature)
                }
                Spacer(minLength: 0)
            }
            .frame(width: nodeViewModel.nodeSize.width + NodeInletView.radius, alignment: .trailing)
        }
        .frame(width: nodeViewModel.nodeSize.width, height: nodeViewModel.nodeSize.height)
        .clipShape(.rect(cornerRadius: cornerRadius()))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius())
                .stroke(nodeViewModel.isSelected ? nodeViewModel.nodeType.color() : .gray, lineWidth: nodeViewModel.isSelected ? 1.5 : 1.0)
        }
    }

    func cornerRadius() -> CGFloat {
        switch nodeViewModel.nodeType {
        case .Graph(graphType: .SubGraph):
            return 5.0
        default:
            return 15.0
        }
    }
}
