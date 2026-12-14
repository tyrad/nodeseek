# SkeletonKit

Swift 6、UIKit、iOS 15+。本地 Swift Package，无第三方依赖。单块布局将所有占位图形合并到一个 `CAShapeLayer`，重复布局为每行使用一个独立裁剪的图层。每个 `SkeletonView` 共用一个透明度动画。页面决定何时显示、如何布局和何时替换为真实内容。

## 单块布局

```swift
import SkeletonKit

let skeleton = SkeletonView { canvas in
    canvas.circle(x: 16, y: 12, diameter: 44)
    canvas.bar(x: 72, y: 14, width: canvas.width - 100, height: 18)
    canvas.bar(x: 72, y: 42, width: 120, height: 12)
}
```

单块布局由调用方提供宽高。也可以先创建 `SkeletonView()`，再给 `layout` 赋值。坐标以点为单位，x 从阅读方向的起始边计算，右至左布局自动镜像。宽高非正的形状会被忽略。尺寸、外观改变时视图会重绘。布局依赖的外部数据或 App 字号变化时，调用 `setNeedsDisplay()`。闭包会被视图保留，捕获持有视图的控制器时用弱引用。

## 重复行

```swift
let list = SkeletonView()
list.rows(count: 10, height: 72) { row, index in
    row.rect(x: 16, y: 15, width: 16, height: 18, cornerRadius: 4)
    let ratio = index.isMultiple(of: 2) ? 0.86 : 0.7
    row.bar(x: 48, y: 15, width: row.width * ratio - 48, height: 18)
    row.bar(x: 48, y: 43, width: 110, height: 12)
}
```

行号从 0 开始，每行独立裁剪，行内 y 从 0 开始。视图提供行数乘行高的固有高度，外部约束可限制显示范围。只为视图范围内的行创建图层，改宽时复用已有图层。`setNeedsDisplay(_:)` 局部更新只重算与该区域相交的行。设置 `layout` 会替换重复行，设为 `nil` 会清空并停动画。

## 外观与生命周期

默认颜色为 `.systemGray5`，不透明度在 1 和 0.45 之间往返，单程 0.8 秒。静态占位可用 `SkeletonView(style: .init(color: .secondarySystemFill, duration: 0))`。背景、卡片和分隔线放在占位层外，防止它们随动画一起变淡。

视图隐藏、移出窗口、窗口隐藏或场景进入后台时停动画。打开「减弱动态效果」后保留静态图形。若父容器隐藏或单元格离屏后仍在窗口内，请同步设置骨架自身的 `isHidden`。默认不拦截触摸，不逐块朗读；需要提示加载时，由页面提供一条本地化的无障碍说明。

## 验证

在 Xcode 打开本目录的 `Package.swift`，选择 SkeletonKit 和 iPhone 模拟器运行测试。也可以在此目录复用仓库的 Make 目标，设置 `SIMULATOR_ID` 为可用模拟器的 UDID 后执行以下命令。

```sh
make -f ../../Makefile xcode-test-full SCHEME=SkeletonKit SIMULATOR_ID="$SIMULATOR_ID" \
  XCODE_BASE='-scheme SkeletonKit -derivedDataPath .build/XcodeDerivedData CODE_SIGNING_ALLOWED=NO -parallel-testing-enabled NO'
```
