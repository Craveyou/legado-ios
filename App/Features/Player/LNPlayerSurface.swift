//
//  LNPlayerSurface.swift
//  画面层：把引擎自己的 UIView 塞进 SwiftUI，零交互。
//
//  用容器包一层的原因：全屏切换时同一个播放视图要在「内嵌容器」和「全屏容器」
//  之间搬动。直接把 UIView 交给 UIViewRepresentable 会在视图被移出层级后
//  丢失父视图关系，这里每次 updateUIView 都检查并补挂，搬回来不会黑屏。
//

import SwiftUI
import UIKit

struct LNPlayerSurface: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> LNPlayerSurfaceContainer {
        let container = LNPlayerSurfaceContainer()
        container.backgroundColor = .black
        container.holder = view
        return container
    }

    func updateUIView(_ uiView: LNPlayerSurfaceContainer, context: Context) {
        uiView.holder = view
    }
}

final class LNPlayerSurfaceContainer: UIView {
    var holder: UIView? {
        didSet { attachIfNeeded() }
    }

    private func attachIfNeeded() {
        guard let holder else { return }
        if holder.superview !== self {
            holder.removeFromSuperview()
            addSubview(holder)
        }
        holder.frame = bounds
        holder.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        holder?.frame = bounds
    }
}
