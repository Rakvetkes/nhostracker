# OCUI Core API

入口为 `local ui = require("ocui")`。目标是 OpenOS / Lua 5.3。Core 实例方法使用 `:`；OC 组件代理按原 API 使用 `.`，例如 `gpu.set(x,y,text)`。

本文描述实际实现的接口。`_` 开头的方法、帧缓冲内部数组、依赖追踪内部字段及 `element.reconcile` 属于内部实现，不作为组件库扩展点。

## 声明节点

| API | 含义 |
| --- | --- |
| `ui.node(props, children)` | 无样式通用节点 |
| `ui.row(props, children)` | 通用节点，并将 `props.layout.direction` 设为 `"row"` |
| `ui.column(props, children)` | 通用节点，并将方向设为 `"column"` |
| `ui.stack(props, children)` | 通用节点，并将方向设为 `"stack"` |
| `ui.define(name, definition)` | 返回一个 `(props, children) -> vnode` 构造函数 |
| `ui.h(definition, props, children)` | 使用稳定 definition 表直接构造 VNode |

`props` 可省略。`children` 接受单个 VNode、VNode 数组、`nil` 或 `false`；数组中的 `nil` / `false` 被移除，适合条件节点。也可传 `props.children`，构造时会将它取出，不保留在运行节点的 `props` 中。

VNode 是描述值：`{type=definition, key=props.key, props=..., children=...}`。不要直接修改运行节点树；在下次 `view` / `build` 返回新的描述。构造器浅复制 props 和子数组，不深复制用户的嵌套表，应用应将已提交的 props 当作不可变值。

`definition` 的表身份与 `key` 共同确定节点身份。请在模块初始化时 `define`，不要在每帧的 `view` 中重新定义类型。

- key 可为字符串或非 NaN 数字；同一父节点下不能重复。相同 key 和类型在兄弟重排后仍保留同一运行节点和局部 state。
- 不同父节点之间不保留身份。改变类型、key，或移除节点会卸载旧节点。
- 无 key 节点按所在兄弟索引匹配。动态列表应给全部项目稳定 key，避免无意重用另一项的状态。

## 通用属性与运行节点

| 属性 | 行为 |
| --- | --- |
| `key` | 同级身份 |
| `layout` | 下一节中的布局参数 |
| `hidden=true` | 整个子树不参与布局、绘制或输入，布局尺寸为零；节点仍挂载并保留 state/定时任务 |
| `disabled=true` | 整个子树不接受输入和焦点；仍布局、绘制 |
| `focusable=true` | 允许取得焦点并参加 Tab 遍历 |
| `pointerEvents="none"` | 本节点及子树不命中指针；不影响键盘焦点 |
| `pointerEvents="children"` | 只允许后代命中指针；本节点不作为命中目标 |
| `theme=tokens` | 覆盖本节点及后代继承的语义 token |
| `measure` / `paint` | 覆盖 definition 的同名回调 |
| `onCapture` / `onEvent` | 覆盖 definition 的同名事件回调 |

未设置 `pointerEvents` 时，通用节点本身可命中。最后一个绘制的子节点最上层，命中测试按相反顺序搜索。Core 不解释其他业务属性，组件可自行读取。

运行节点字段：`type`、`key`、`props`、`parent`、`children`、`state`、`alive`、`bounds`、`clip`、`theme`、`ctx`、`runtime`。`bounds` 和 `clip` 是绝对屏幕矩形 `{x,y,width,height}`；坐标从 1 开始，包含左/上边界，不包含右/下边界。布局结束前它们尚未就绪。`node.theme` 等同于 `node.ctx.theme`。

| 节点方法 | 行为 |
| --- | --- |
| `node:invalidate()` | 安排下一帧；普通 `node.state` 表的修改不会自动触发它 |
| `node:focus()` | 尝试取得焦点，返回布尔值 |
| `node:defer(cleanup)` | 登记无参清理函数，卸载时按登记逆序执行；返回原函数 |
| `node:after(seconds, fn)` | 创建属于节点的一次定时任务，返回 ID |
| `node:every(seconds, fn)` | 创建属于节点的重复定时任务，返回 ID |
| `node:effect(fn, options)` | 创建 state effect，卸载时自动 dispose |

节点所属定时任务在卸载时自动取消；回调签名为 `fn(runtime, timerId)`。取消一个任务使用 `node.runtime:cancel(id)`。隐藏不等于卸载，因此隐藏节点的 effect 与定时任务继续存在。

回调 context：

| 字段 | 含义 |
| --- | --- |
| `ctx.runtime` | 当前 Runtime |
| `ctx.theme` | 当前节点已继承/覆盖的 token 表；根 view 的 context 是根主题 |
| `ctx.invalidate()` | 请求更新，无须传 self |

节点 context 会在协调时更新。长期回调如需最新主题，应读取 `node.ctx.theme`，避免永久捕获旧 context。

## Definition：组件库接口

所有回调均可省略。没有默认外观、事件动作或测量文本逻辑。

| 回调 | 时机与返回值 |
| --- | --- |
| `create(node, ctx)` | 创建运行节点时调用一次，返回局部 state 表或 nil；nil 使用已有空表 |
| `build(node, ctx)` | 每次协调时构建内部描述，返回单个 VNode、数组、nil 或 false |
| `mount(node, ctx)` | 子节点完成创建/挂载后调用一次；此时本帧布局和 events 根树提交尚未完成 |
| `update(node, oldProps, ctx)` | 重用节点时调用，`node.props` 已是新值；在协调它的子节点之前执行 |
| `unmount(node, ctx)` | 节点退出树时调用；子节点先按逆序卸载，之后执行本节点清理函数 |
| `measure(node, constraints, ctx)` | 返回内在内容宽、高；无 GPU 操作，具体语义见布局 |
| `paint(node, canvas, ctx)` | 用节点局部 Canvas 绘制；父节点先绘制，子节点随后按数组顺序绘制 |
| `onCapture(event, node, ctx)` | 事件捕获回调 |
| `onEvent(event, node, ctx)` | 事件目标/冒泡回调 |

`build` 存在时，其返回值替代构造器传入的 children。需要可插入内容的组件，可显式定义一个业务 prop 保存内容描述，再由 `build` 组合；不要将旧的 `node.children` 运行节点直接作为新 VNode 返回。

`create`、`mount` 等生命周期只从 definition 读取；props 不覆盖生命周期。`props.measure/paint/onCapture/onEvent` 则分别替代同名 definition 回调，不会同时调用两份。

稳定节点的 `state` 保留到卸载。它是普通表；若需要自动更新，应在里面保存 signal，或修改普通字段后显式 `invalidate()`。不要在 `view` / `build` / `measure` / `paint` 中无条件修改依赖它们自身的状态。

第一次挂载时若需主动取得焦点，等待树完成首次布局提交：

```lua
mount = function(node)
  node:after(0, function() node:focus() end)
end
```

使用单次 `render()` 而不运行事件循环时，需要继续 `step()` 才会执行定时任务。正常 `run()` 会处理它。

## Layout

`ui.Layout.measure(node, constraints, ctx) -> width, height` 用于单独测量运行节点；`ui.Layout.layout(root, viewportWidth, viewportHeight, ctx)` 写入全树 bounds/clip。正常应用由 Runtime 调用。

`constraints` 为 `{minWidth=0,minHeight=0,maxWidth=math.huge,maxHeight=math.huge}`，未提供字段使用这些默认值。最大值可无限，最小值必须有限。公开约束和样式尺寸是非负整数；x/y 是可带负号的整数；Flex 权重是有限非负数。

`props.layout`：

| 字段 | 默认值 | 行为 |
| --- | --- | --- |
| `direction` | `"stack"` | `"row"` 横向、`"column"` 纵向、`"stack"` 重叠 |
| `width`, `height` | auto | 指定外部字符格尺寸，包含 padding |
| `minWidth`, `minHeight` | 0 | 最小外部尺寸 |
| `maxWidth`, `maxHeight` | 无限制 | 最大外部尺寸；省略表示无限，不传 `math.huge` |
| `padding` | 0 | 单个整数，或 `{left=0,right=0,top=0,bottom=0}` |
| `gap` | 0 | Row/Column 可见项目之间的固定间隔 |
| `basis` | 内在主轴尺寸 | Row/Column 的 Flex 初始主轴尺寸 |
| `flexGrow` | 0 | 分配多余主轴空间的权重 |
| `flexShrink` | 0 | 缩减不足主轴空间的权重，实际权重乘原始 basis |
| `align` | `"stretch"` | `"start"` / `"center"` / `"end"` / `"stretch"` |
| `alignSelf` | 继承父 align | 此项目的对齐覆盖 |
| `justify` | `"start"` | Row/Column 主轴 `"start"` / `"center"` / `"end"` / `"space-between"` |
| `x`, `y` | 0 | Stack 中相对 padding 内区域的偏移，不是屏幕坐标 |

Row/Column 的 align 作用于交叉轴；stretch 仅伸展 auto 交叉尺寸，不覆盖显式宽/高，并遵守 max。Stack 的 align 同时作用于两个轴，按同样规则拉伸 auto 尺寸，之后加 x/y 偏移。Stack 不使用 justify/gap/basis/grow/shrink。Root 始终填满实际 viewport；Root 的布局尺寸不能改变物理屏幕大小。

测量与 Flex 的顺序：

1. 无自定义 measure 时，根据子节点求内在尺寸；row 是主轴求和、交叉轴取最大，column 相反，stack 取带偏移的包围尺寸。
2. Row/Column 先测自然主轴尺寸，避免在 shrink 前将所有项目提前压到父宽；basis 可覆盖自然主轴尺寸。
3. 按 Grow/Shrink 分配可用空间，到达 min/max 的项目冻结，其余继续分配。使用最大余数法转为整数，同余数按兄弟顺序分配；只要约束允许，整数预算保持不变。
4. 用分配后的主轴尺寸重新测量 auto 交叉尺寸。因此测量回调可据此计算换行高度。
5. 计算对齐及最终矩形，交集到自身和所有祖先的 clip。

当项目 min 或固定 gap 已无法容纳时，允许内容溢出并裁剪，不产生负数尺寸。默认 `flexShrink=0`，不会自动缩小固定项目。公开测量中的父最大约束优先于矛盾的子最小尺寸。

自定义 `measure` 返回的是**内容**尺寸；布局会增加 padding，再应用显式外部尺寸和 min/max。传入回调的约束已减去 padding。显式外部 width/height 会缩窄对应内容约束。回调必须返回有限非负数字，小数向上取整；内在测量阶段的最大值可能为 `math.huge`。回调替代该节点的子树内在测量，但子节点仍会被排布。

测量应无副作用。每次公开调用都有自己的缓存，本帧相同节点与相同约束可复用结果；缓存不跨帧。没有百分比、主轴自动折行、margin、grid、溢出逃逸或滚动策略。

## Renderer 与 Canvas

`ui.Renderer.new(gpu, options)` 可脱离 Runtime 单独使用。GPU 使用 OC 点调用接口，方法既可为普通 function，也可为 OC 原生带 `__call` 的 table；options：`unicode` 注入有 `charWidth` 的 Unicode API、`foreground=0xFFFFFF`、`background=0`。默认优先加载 OpenOS `unicode`；宿主 Lua 5.3 无该模块时使用近似备用宽度表。

| Renderer 方法/字段 | 行为 |
| --- | --- |
| `width`, `height` | 当前目标画面大小 |
| `resize(width,height)` | 正整数尺寸；重建目标画面并使提交缓存失效 |
| `begin(fg,bg)` | 用指定或当前默认前景/背景清空**内存目标画面**，不立即调用 GPU |
| `canvas(rect)` | 创建局部原点为 rect.x/y 的画布；省略 rect 为整屏 |
| `invalidate()` | 忘记已提交画面和 GPU 色彩缓存；下次 flush 完整提交 |
| `flush()` | 提交差异，返回 `{setCalls,colorCalls,cells}` |
| `getCell(x,y)` | 返回目标格的副本 `{char,foreground,background,width}`，越过右/下边界返回 nil |

`cells` 统计实际提交横向区间占用的字符格数，宽字符按两格计，不代表 Lua 码点数。所有颜色是 RGB 整数 `0..0xFFFFFF`；无 palette-index 参数。GPU 负责实际色深量化。

帧数组和行差分暂存数组会复用。此优化减少临时分配，不改变 flush 的区间选择；不表示脏行已合并为 GPU fill，也不表示采用硬件 VRAM。

Canvas 局部坐标从 1 开始：

| Canvas 方法 | 行为 |
| --- | --- |
| `set(x,y,char,fg,bg)` | 写一个 UTF-8 码点，返回是否成功写入；字符必须显示宽度 0/1/2，零宽不写 |
| `text(x,y,text,fg,bg)` | 写 UTF-8 字符串；`\n` 换至起始 x 的下一行，忽略 `\r`；返回 Canvas |
| `fill(x,y,w,h,char,fg,bg)` | 填矩形；默认字符为空格，只接受显示宽度 1 的单码点；返回 Canvas |
| `halfPixel(x,y,color)` | x 仍是字符列，y 是双倍纵向坐标；奇数为上半格，偶数为下半格；返回是否写入 |
| `clip(rect)` | 返回进一步裁剪的 Canvas，rect 使用当前局部坐标，**不移动原点** |
| `measureText(text)` | 返回最长行字符格宽度及行数；空字符串为 0,1 |
| `width`, `height` | 初始 Canvas 的范围大小；后续 clip 不改这两个字段 |

未传 fg/bg 使用 Renderer 当前默认色，不继承已存在格的前景/背景。矩形尺寸可为 0；Canvas 允许带负号的整数坐标以便裁剪。无隐式文本折行、字符透明背景或 alpha 混合。

宽字符占两格，内部第二格宽度为 0、char 为空串。跨裁剪边界时整个新字符被跳过。覆盖已存在宽字符任意一格会先清掉它的两格，以避免残留尾格；不能把一个宽字符裁成半个显示。半像素覆盖普通字符时，另一半以原格背景为准；遇到 `▀` / `▄` / `█` 则保留它对应的另半颜色。

`flush` 按行合并同色的连续脏区间，不跨行、不合并隔着未变格的区间。失败（抛错或 GPU 返回 false / nil,reason）会使全部提交和颜色缓存失效并抛出错误；独立使用时调用者可重试完整画面。Runtime 会进入统一故障清理。外部写屏、换调色板等不可自动完全察觉，需主动 `invalidate()` / `app:invalidateScreen()`。

## Events

`ui.Events.new({root,screen,keyboards,context,onInvalidate})`。正常由 Runtime 管理；单独使用时输入树需有 parent/children/alive/props/bounds/clip。

`screen` 过滤指针信号的屏幕地址。`keyboards` 是 `{[keyboardAddress]=true}` 集合：nil 接受所有键盘，空表拒绝全部。实际 Runtime 即使注入 GPU，也会尝试加载 component 并从绑定屏幕取得键盘列表；仅在无 component 的宿主环境中默认接受全部键盘。屏幕查询失败时使用空集合，避免误收其他键盘。

| Events 方法 | 行为 |
| --- | --- |
| `setRoot(root)` | 换为当前运行树并清理失效焦点/捕获 |
| `hitTest(x,y)` | 返回坐标处最深、最上层的可交互节点，或 nil |
| `dispatch(name,...)` | 接受原始 OC 信号 payload，返回事件或 nil；无关类型/地址返回 nil |
| `focus(node)` | 设置焦点，要求节点可达、存活、可交互且 focusable；nil 清除；返回布尔值 |
| `focusNext(reverse)` | 按树顺序循环切换焦点；reverse 为 true 时反向 |
| `getFocus()` | 清理失效状态后返回焦点节点或 nil |
| `capture(node,button,player)` | 为玩家+按钮捕获指针，返回布尔值 |
| `release(button,player)` | 释放对应捕获，返回是否存在捕获 |
| `prune()` | 清理已卸载、不可达、隐藏、禁用的焦点/捕获 |
| `dispose()` | 丢弃焦点、捕获、Shift 状态和树引用，不发离焦事件 |

接收以下原始 OC 信号，参数不要改序：

```text
touch(screen, x, y, button, player)
drag(screen, x, y, button, player)
drop(screen, x, y, button, player)
scroll(screen, x, y, direction, player)
key_down(keyboard, char, code, player)
key_up(keyboard, char, code, player)
clipboard(keyboard, text, player)
```

事件字段：

| 字段 | 说明 |
| --- | --- |
| `type` | 原始类型，或焦点变化生成的 `focus` / `blur` |
| `target` | 最终命中/捕获/焦点目标，空白可为 nil |
| `currentTarget`, `phase` | 当前回调节点，以及 `capture` / `target` / `bubble` |
| `x`, `y` | 指针屏幕坐标；保留原始值，包括可能的小数 |
| `localX`, `localY` | 对 currentTarget 的局部指针坐标 |
| `address`, `player` | 原始来源地址、玩家名，后者可能缺省 |
| `button` | touch/drag/drop 的按钮编号；scroll 不设置 |
| `direction` | scroll 的原始方向，不重新解释符号 |
| `char`, `code` | key_down/up 的字符码点值和扫描码；char 仍为数字 |
| `shift` | 根据同键盘、同玩家的扫描码 42/54 按下/释放维护的状态 |
| `text` | clipboard 的字符串 |
| `relatedTarget` | focus/blur 中前一个或下一个焦点 |
| `defaultPrevented`, `propagationStopped`, `immediatePropagationStopped` | 初始 false，对应方法调用后为 true |

`currentTarget/phase/localX/localY` 只在回调执行期间有效，分发结束后清除。没有 modifier 总表、hover、合成 click、双击、点击计数或文本编辑默认动作。

| Event 方法 | 行为 |
| --- | --- |
| `stopPropagation()` | 停止继续跨节点传播，仍可执行同一目标的另一个回调 |
| `stopImmediatePropagation()` | 同时阻止当前目标尚未执行的回调 |
| `preventDefault()` | 阻止 Core 的默认触摸取焦点或 Tab 遍历 |
| `capturePointer()` | 为 currentTarget（无则 target）捕获当前按钮+玩家；无 button 返回 false |
| `releasePointer()` | 释放当前按钮+玩家的捕获 |
| `focus(node)` | 将焦点移至参数节点；省略则当前回调/目标节点 |

传播顺序是根到目标父的捕获、目标的 `onCapture`、目标的 `onEvent`、目标父到根的冒泡。两个目标回调的 phase 都是 `target`。路径在开始时快照，期间死亡的节点跳过。`preventDefault` 与停止传播相互独立。

touch 默认沿命中目标向上找最近的 focusable 祖先，找不到则清除焦点；空白 touch 同样清除。焦点变化产生通用 focus/blur，并触发重绘。`key_down` 扫描码 15 默认按树顺序循环选择 focusable 节点，Shift 反向；handler 可 preventDefault 接管 Tab。

捕获按玩家与按钮分别记录，之后 drag/drop 可在目标区域外送到捕获节点。drop 即使 handler 抛错也释放捕获；新的同玩家同按钮 touch 先清理旧手势。scroll 始终命中坐标位置，不跟随按钮捕获。一个 Events/Runtime 只有一个焦点，多玩家键盘焦点共享。

## State

| API | 行为 |
| --- | --- |
| `ui.signal(initial)` | 创建 signal |
| `signal:get()` | 读取并为当前 effect/渲染登记依赖 |
| `signal:peek()` | 不登记依赖的读取 |
| `signal:set(value)` | Lua `==` 与原值相等则返回 false，否则更新并通知，返回 true |
| `signal:update(fn)` | 将当前值交给 fn，以其返回值 set |
| `signal:subscribe(fn)` | 登记 `fn(newValue,oldValue)`，不立即调用；返回取消函数 |
| `ui.computed(fn)` | 创建即时派生值，自动追踪 fn 的依赖 |
| `computed:get()/peek()/subscribe(fn)` | 同 signal 的读取/订阅接口，不可 set |
| `computed:dispose()` | 停止派生计算；已有最后值仍可读取 |
| `ui.effect(fn, options)` | 创建动态依赖 effect，返回 job |
| `job:run()` | 手动重新运行并重收集依赖 |
| `job:dispose()` | 移除依赖与清理，幂等 |
| `ui.batch(fn,...)` | 推迟排队通知到最外层 batch 结束，并保留函数返回值 |
| `ui.untracked(fn,...)` | 运行 fn 时暂不登记读取依赖，保留返回值 |

effect 默认立即执行，options 支持 `lazy=true` 和 `scheduler(job)`。自定义 scheduler 负责决定何时 `job:run()`；Runtime 使用它将多次变更合并到后续帧。effect 函数可返回无参 cleanup，在下一次执行之前及 dispose 时调用；cleanup 的读取不登记依赖。

signal 表值只按引用比较。直接修改表内字段不会通知；应换新表或使用独立 signal。batch 不回滚数据，即使函数抛错也已发生修改，仍尝试发出通知。排队作业会去重；computed 作业优先于普通 effect，因此无副作用的派生链先稳定，再通知普通 effect。同一派生节点在复杂图内仍可能多次计算；这不是数据回滚或隔离事务。Runtime 把事件批次的多次变更合并到下一帧。

普通 `ui.effect`、`computed`、subscribe 的生命周期由调用者负责；节点内使用 `node:effect`，或 `node:defer(function() derived:dispose() end)` / `node:defer(unsubscribe)` 绑定清理。避免依赖自身并持续修改它，循环更新会抛错而不会无限运行。

## Theme

`ui.theme.extend(parent, overrides)` 浅复制 overrides，并通过 parent 查找缺失 token；`ui.theme.get(theme, token, fallback)` 在值为 nil 时回退。token 是平坦键，可用 `"surface"`、`"spacing.small"` 等语义名；点号不会形成嵌套树。false 和 0 是有效值，nil 表示没有覆盖。

Runtime 的 `options.theme` 是根 token 集合，节点 `props.theme` 逐层继承。Core 只消费 `foreground` 和 `background`（默认白与黑）作为清帧色；其他 token 由组件自行读取，无具体控件默认样式。

`app:setTheme(tokens)` 替换根 token 集合并安排更新；不会与旧根主题深合并。主题表是浅继承值，不响应式追踪原地修改；请在声明中给新覆盖表、调用 setTheme，或显式 invalidate。节点重协调后才能看到新的继承 context。

## Runtime

`ui.new(options)` 等价于 `ui.Runtime.new(options)`。

| option | 默认值 | 含义 |
| --- | --- | --- |
| `view(ctx)` | 必填 | 返回单个根 VNode，多根请包在 row/column/stack |
| `gpu` | `component.gpu` | 可注入 OC 接口兼容代理/mock |
| `component` | 尝试加载 OpenOS component | 用于 GPU 选择及绑定屏幕键盘发现；注入 GPU 时也会尝试加载 |
| `screen` | `gpu.getScreen()` | 本 Runtime 的屏幕地址，运行中不得改变绑定 |
| `keyboards` | 自动从屏幕取得 | 显式键盘地址集合；空表禁用全部键盘输入 |
| `unicode` | OpenOS unicode / 宿主备用 | 字符宽度 API |
| `theme` | 空 token 表 | 根主题 |
| `fps` | 20 | 按帧开始时间限制的最高频率，有限正数；慢帧耗时已计入间隔 |
| `pollInterval` | 0.5 秒 | viewport、色深及外部绑定状态检查周期，有限正数 |
| `pull(timeout)` | `event.pull` | 可注入事件源，返回原始信号及 payload |
| `clock()` | `computer.uptime` / `os.clock` | 可注入单调秒时钟 |
| `term` | 实际 OC GPU 场景加载 term | 可注入终端适配器用于恢复光标/闪烁；宿主 GPU 注入默认不加载 |
| `onSignal(runtime,name,...)` | 无 | 观察原始信号，可在这里接业务信号或请求 stop |
| `clearOnExit` | true | 正常/错误清理时清屏；false 保留画面 |

`pull` 必须遵守给定超时，`clock` 必须单调推进；测试替身由测试负责。`onSignal` 在通用事件分发之前执行；中断信号由 Core 直接处理，不调用该观察器。键盘地址过滤由 Events 层执行，因此自行处理 onSignal 中的键盘信号时，应按应用需要检查来源。

| Runtime 方法 | 返回值与行为 |
| --- | --- |
| `run()` | 循环直到 stop/中断/故障，最终清理；正常 true，失败 `nil,error` |
| `step(timeout)` | 最多等待 timeout 秒并处理一次事件迭代；省略为 pollInterval，0 为非阻塞；成功 true，失败 `nil,error` |
| `render()` | 立即协调、布局、绘制并提交，不等待 fps；成功返回 stats，失败 `nil,error` |
| `dispatch(name,...)` | 向 Runtime 注入原始信号，批量处理状态通知；成功 true，失败 `nil,error`；不立即提交下一帧 |
| `invalidate()` | 请求下一帧，保留已提交帧缓存 |
| `invalidateScreen()` | 同时令 GPU 帧/颜色缓存失效，下一帧完整提交 |
| `setTheme(tokens)` | 替换根主题并请求下一帧 |
| `after(seconds,fn,owner)` | 一次任务，延迟可为 0；返回 ID |
| `every(seconds,fn,owner)` | 重复任务，间隔必须大于 0；返回 ID |
| `cancel(id)` | 取消任务，返回是否存在 |
| `stop()` | 请求停止；run 会 dispose，嵌入循环的调用者仍需 dispose |
| `dispose()` | 幂等清理；正常 true，清理失败 `nil,error` |

定时任务回调为 `fn(runtime,id)`，按到期时间、再按 ID 顺序执行。重复任务按本次处理时间加 interval 安排下一次，不为错过的周期补发。回调中可 cancel；一次任务在回调前移出集合。owner 若提供，必须是当前 Runtime 的存活节点，卸载时自动取消。定时函数本身不是响应式 effect；改 signal 会触发更新，改普通字段需 invalidate。

`step` 同时考虑帧截止、定时任务及轮询时间，不持续忙等。首次 view 自动绘制；识别到本屏幕 resize 立即读实际 viewport 并重绘，同时用轮询补足没有事件的 viewport/depth 改变。没有注册需要卸载的全局 OpenOS event listener 或 event timer。

普通输入被分发不等于必须重画。自动重绘由已被渲染依赖追踪的 signal 和焦点变化触发；普通 node.state、外部模型或闭包字段改变后必须显式 invalidate。只读 key_up、无变化 scroll 等不会强制执行 view/layout/paint。`render()` 仍是忽略限帧的立即提交接口。

Runtime 可读字段包括 `root`、`renderer`、`events`、`theme`、`context`、`stats`、`screen`、`closed`、`stopped`、`error`。使用这些对象的公开方法，不改它们的内部树/缓存。停止后新建 Runtime 重新启动；dispose 后不能继续 render/step/dispatch。

退出时恢复保存的屏幕前景/背景（包含 palette 标志）、活动缓冲页、终端光标及闪烁。默认按原背景清空整块分辨率范围，不保存原画面。不会改或恢复分辨率、viewport、色深、调色板。若检测到 GPU 已绑定另一屏幕，则避免在该新屏幕清屏或恢复色彩；清理仍尝试释放自身资源。强制进程终止、机器关机或宿主崩溃不保证清理执行。
