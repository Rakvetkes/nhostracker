# OCUI Core

面向 GTNH 2.8.4、OpenComputers、OpenOS 和 **Lua 5.3** 的纯 Lua 声明式 UI 基础设施。无需资源包或第三方 Lua 库。

它提供字符帧缓冲、布局、稳定节点树、事件、响应式状态、主题和运行循环。**不提供 Button、Input、Label、Switch 或其他具体控件**。`node` 是无样式通用节点，`row`、`column`、`stack` 只声明排布方式；测试和示例使用通用节点及测试替身。

## 安装与运行

保留原有 `/home/widgets.lua`。将本目录整体复制到 OC 文件系统的 `/home/ocui-core/`，最终应有：

```text
/home/
  widgets.lua                 原来的视觉试验页，保留
  ocui-core/
    ocui.lua
    ocui/
    examples/probe.lua
    examples/offline.lua
    tests/run.lua
    README.md
    API.md
```

本项目不修改 OpenOS 系统文件、`/lib`、`package.path` 配置文件或启动脚本。在 OpenOS 中执行：

```sh
cd /home/ocui-core
lua tests/run.lua
lua examples/probe.lua
```

更新代码后，OpenOS 的 `require` 仍可能使用旧模块缓存。先退出 UI，再重启这台 OC 电脑后运行示例即可；无需重启 Minecraft 服务器。`probe.lua` 默认自动使用 `component.gpu`，不要求手工传入 GPU 参数。

测试不访问真实 GPU、键盘或屏幕。`probe.lua` 会使用当前 GPU 和屏幕运行通用节点诊断页，检查 touch/drag/drop/scroll、Tab/Shift-Tab、键盘、粘贴和焦点；按 Ctrl+C 请求退出。退出时恢复 GPU 颜色、光标及闪烁状态，默认清空屏幕。页面内容不是控件库或预设视觉风格。

只看离线帧提交统计，可运行 `lua examples/offline.lua`。它用 mock GPU 打印首帧、相同帧及单个宽字符变化后的调用数量，也可在普通 Lua 5.3 上运行。

性能排查见 [PERFORMANCE.md](PERFORMANCE.md)。`lua examples/perf.lua` 复现 mock 调用数量和宿主临时分配；`lua examples/profile.lua` 在当前 OC 的真实 GPU 上测量不同变化的帧耗时和提交数量，完成清理后才打印结果。

自己的应用放在同一项目根目录时，可以在文件开头添加：

```lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local ui = require("ocui")
```

这些相对路径以当前工作目录为准，因此请先 `cd /home/ocui-core`。若应用放在其他目录，改为该安装目录的绝对模块路径即可。修改只作用于当前 Lua 进程。

## 声明式使用方式

下面只创建无样式布局树，画面本身为空白，没有实现任何具体控件：

```lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local ui = require("ocui")
local size = ui.signal(4)

local app = ui.new({
  view = function(ctx)
    return ui.row({layout = {padding = 1, gap = 1}}, {
      ui.node({key = "fixed", layout = {width = size:get()}}),
      ui.node({key = "flex", layout = {flexGrow = 1}})
    })
  end,
  onSignal = function(runtime, name, address, char)
    if name == "key_down" and char == string.byte("q") then runtime:stop() end
  end
})

local ok, err = app:run()
if not ok then io.stderr:write(tostring(err) .. "\n") end
```

`view` 读到的 signal 会自动成为依赖。之后 `size:set(8)` 只修改数据，运行时会安排下一帧，重新描述与协调树、布局、绘制，并仅提交变化的字符格。`node.state` 则是保留局部数据的普通 Lua 表，直接修改后须调用 `node:invalidate()`。

具体控件库以后只需依赖 [API.md](API.md)：定义节点的测量、绘制、事件处理和必要生命周期，通过 Canvas 绘图、通过事件对象交互。Core 不识别控件名称，也没有按 Button/Input 类型分支。

## 模块边界

| 文件 | 职责 | 不负责 |
| --- | --- | --- |
| `ocui.lua` | 公开入口与构造器 | 具体控件 |
| `ocui/renderer.lua` | 字符格、前景/背景、宽字符、裁剪、半像素、差分 GPU 提交 | 节点树、主题语义、布局 |
| `ocui/layout.lua` | 测量、尺寸约束、Row/Column Flex、Stack、padding/gap/align | GPU 与输入 |
| `ocui/element.lua` | VNode 协调、同级稳定 key、生命周期、状态保持、清理 | 控件视觉与行为 |
| `ocui/events.lua` | 原始信号转换、命中、焦点、捕获、捕获/目标/冒泡传播 | hover、合成 click、文本编辑规则 |
| `ocui/state.lua` | signal、computed、effect、batch、依赖追踪 | 直接绘图、业务状态模型 |
| `ocui/theme.lua` | 平坦语义 token 的继承、覆盖和回退 | 控件默认样式、视觉规范 |
| `ocui/runtime.lua` | 事件循环、帧调度、定时任务、尺寸检测、异常与退出清理 | 业务页面、具体交互策略 |

模块可单独使用。例如脱离 Runtime，向 Renderer 注入 mock GPU；或仅对通用节点树运行 Layout。正常应用使用 `ui.new` 连接它们。

## 实际 OC 行为与取舍

- 所有屏幕和 Canvas 坐标均为 1 起点的字符格；布局尺寸、padding 和 gap 是整数。事件保留 OC 提供的坐标，不凭空推测鼠标位置。没有 hover。
- 使用 OpenOS 原生 `unicode.charWidth` 确定游戏中的字符宽度，不使用 Lua 字节长度居中或切片。宽字符占两格，越过裁剪边界的整个字符会被跳过；覆盖旧宽字符的一半会清除它原来的两格。这可能影响覆盖节点裁剪边界外的旧字符另一半，是 GPU 字符不可拆分的限制。
- 支持 UTF-8 码点和换行，不实现 Unicode 字素簇、组合字符附着、emoji 排版、双向文字、制表符展开或终端转义序列。零宽码点被跳过。宿主 Lua 的备用宽度表仅供无 OC 环境使用；游戏内以原生 Unicode 模块为准。
- 颜色以 `0xRRGGBB` 提交，1/4/8 位色深的量化由 GPU 完成，不改调色板。低色深下相近语义色可能合并，应用应自行选择足够对比的 token。
- 半像素使用 Unicode 上半块 `▀`，每个字符格对应纵向两个采样点，不是独立像素硬件。字体字形、屏幕比例和色深仍影响最终观感。
- 不分配 GPU VRAM 页面，不依赖 `bitblt`、`copy` 或高阶 GPU 功能。若 GPU 支持活动缓冲区，运行时会暂时选择屏幕缓冲区 0，退出时恢复原来的活动页。
- 首帧或失效后的帧完整提交；后续仅提交变化的格，合并同色连续横向区间，并缓存当前 GPU 前景/背景。完全相同的帧产生零 GPU 写调用。目标帧、提交帧和行差分数组复用，减少临时分配；内存画面仍按帧清空并重画，差分扫描为 `O(宽×高)`，没有局部节点绘制缓存。
- 默认按帧开始时间限制到最多 20 FPS，绘制已超过间隔时不再额外休息 50 ms。signal 变化、焦点变化或显式 invalidate 才安排重绘，只读输入不重建整树。默认每 0.5 秒轮询 viewport 与色深，并处理本屏幕的 `screen_resized`；等待输入会被事件提前唤醒。色深变化会强制完整重绘。GPU 绑定屏幕或活动缓冲区被其他程序改变时，运行时停止并清理。
- 运行时独占它使用的 GPU/屏幕。不要同时让其他线程、终端输出或事件监听器向该屏幕绘图。若主动在外部写过屏幕，应调用 `app:invalidateScreen()`；仅 `app:invalidate()` 不会放弃差分缓存。
- 采用单行 Flex，无 CSS 百分比、自动换行或溢出绘制。自定义 `measure` 可在分到的主轴尺寸内计算自身换行。所有节点被自身和祖先边界裁剪；滚动、浮层、选择和编辑策略由后续组件基于公开机制构建。
- 焦点在一个 Runtime 内全局共享；多玩家拥有分开的指针捕获，但共享键盘焦点。触摸和拖动还取决于屏幕硬件是否产生对应信号。

上述设计优先减少昂贵的 GPU 组件调用，同时保留简单可测试的内存模型。内存使用随屏幕格数和节点数增长；大量不同色的零散变化仍可能产生很多 GPU 调用，实际机器上需要根据屏幕尺寸、内存与帧率调节。

## 退出、故障与资源所有权

`app:run()` 正常结束返回 `true`；事件、测量、绘制或定时任务抛错时，执行清理并返回 `nil, error`。`interrupted` 信号也会请求正常停止。节点卸载时尝试执行全部清理函数，自动取消所属定时任务及 `node:effect`，运行时释放自己的依赖追踪和输入状态，并恢复保存的 GPU 颜色、活动页、终端光标和闪烁状态。

Core 不快照或恢复原来的整屏文字；默认退出时使用原来的背景色清屏，可设置 `clearOnExit=false` 保留最后画面。它不改变分辨率、viewport、色深或调色板，也不回滚其他程序主动进行的这些修改。

OpenOS 的常规中断可进入上述清理路径；强制终止进程、机器关机或宿主崩溃无法保证 Lua 清理代码得到执行。使用 `render()` / `step()` 嵌入自己的事件循环时，调用者须最终执行 `dispose()`。异步业务资源应通过 `node:defer(cleanup)` 显式登记。

## 验证范围

本次验证结果：**91 项命名测试通过，0 项失败**。测试覆盖 Renderer、Layout、Element、Events、State、Theme 和 Runtime，使用通用节点、mock GPU、虚拟时间和注入的信号源。包括宽字符覆盖、差分调用、GPU 部分失败、Flex 分配、key 重排保留状态、事件传播和捕获、焦点、响应式更新、尺寸/色深变化、定时任务以及错误清理。详细记录见 [VALIDATION.md](VALIDATION.md)。

本次开发在本机服务器模组附带的 **OpenComputers Lua+Eris 5.3 引擎** 中执行这些测试，GPU 和事件仍是 mock。**没有进入 GTNH 游戏实际驱动屏幕、点击或测量延迟/耗电**；mock 不模拟字体观感、RGB 量化误差、真实组件调用预算或低内存机器的 GC 停顿。`examples/probe.lua` 用于在目标 OC 机器上补充检查这些部分。

实现依据包括 OpenComputers 官方的 [GPU API](https://ocdoc.cil.li/component:gpu)、[组件信号](https://ocdoc.cil.li/component:signals)、[Unicode API](https://ocdoc.cil.li/api:unicode) 和 [Event API](https://ocdoc.cil.li/api:event)。运行时仍以 GTNH 所带版本的实际可用方法为准，通过特性检测避开可选 GPU 方法。
