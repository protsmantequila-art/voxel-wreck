# VoxelWreck

原创体素破坏沙盒游戏，目标平台 iPad Pro M5 / iPadOS 27。**当前交付 `v0.3.0`：格栅湾（Gridhaven）城市地图 + 修复「一进去房子就塌」+ 修复「巨卡」**，一个 IPA 一次装好。

名称、美术、关卡、音效均为原创；不使用任何受版权保护的素材，音效后续全部程序合成。「纽约」只取曼哈顿式棋盘街区、大道/横街、退台塔冠与中央绿廊的**意象**，街区编号、楼体、配色、地标、名称全部原创，不还原任何真实城市或建筑。

## 技术方案（5 行）

1. `VoxelCore` 是纯 Swift 包，不依赖 Metal：分块体素存储、参数化城市生成、贪心合并网格、6 邻接连通性与承重求解、破坏/灾难模拟，可在 Linux / CI 无头测试；`Renderer`(Metal)、`Game`、`App` 分模块。
2. 场景由 10 cm 体素构成，16³ 分块稀疏存储；跨块邻居查询保证块间无重复面或缝隙；网格**按块增量重建并合批成一个顶点缓冲**，每帧 1 次 draw call。
3. 物理层按需求**优先 Jolt Physics**（薄 C / Objective-C++ 封装），不手写求解器；进入刚体物理阶段前先做可集成性验证，结论见下方专节。当前碎块下落是确定性离散体素步进，不是刚体求解器。
4. 打包：XcodeGen `project.yml` → GitHub Actions macOS runner（测试门禁 → `CODE_SIGNING_ALLOWED=NO` 归档 → `Payload` 压成未签名 IPA → 发布 Release）。
5. 架构从第一天防「坍塌卡半空」：支撑只来自地基、细连接断裂、悬挑上限、预兆绝对超时、每 0.5 秒看门狗、调试视图与自动化测试已落地；**初始场景 100% 稳定**由无头测试硬性断言。

## 本轮修复的真机反馈

| 反馈 | 根因 | 修复 |
| --- | --- | --- |
| 一进去房子就塌 | `DestructionSim.init` 主动跑「收敛」；悬挑上限 8 把大跨度楼板判悬空、荷载逐列累加把玻璃/砖判超载，玩家没碰就把整栋楼转成几百个碎块 | 初始只做一次支撑求解、**不做破坏性收敛**；城市配套悬挑上限 16；运行时关闭超载连锁，坍塌由 6 邻接连通性驱动；新增「空跑 4 秒不得出现碎块/悬空/状态变化」的门禁测试 |
| 巨卡 | 那几百个碎块让每帧退化成「值拷贝 10 万体素 + 全量支撑重算 + 最多 16 轮连锁 + 379 次 draw call」，还叠加每 0.5 秒两次全量扫描 | 静止帧 `step` 直接返回（O(1)）；悬空计数/列表只在重算时更新一次；**379 块合批成 1 个 MTLBuffer、1 次绘制**；`revision` 门控让静止帧完全跳过网格重建；碎块数量封顶 48 |
| 一个地图都没有 | 场景只有一栋孤楼 + 空广场；相机出生点在 `(0, 1.9, -22)` 米，而城区只有 ±7.2 米——**相机在城外 13 米**，起雾后基本是空的 | 新增 4×4 棋盘街区城市；相机移到中央绿廊南缘的街道内，朝北正对一排错落高楼；「发射」改为沿准星射线找最近的实体素（原来固定 10 米经常打空或穿墙） |

## 当前实现

| 模块 | 内容 |
| --- | --- |
| `VoxelCore` 城市 | `Gridhaven`：4×4 棋盘街区、南北大道/东西街（沥青路面、人行道、车道中线、路口斑马线）、12 栋错落楼（4 种原创立面：砖 loft / 玻璃幕墙 / 混凝土网格 / 钢框架、贯通落地承重柱、环形楼板、窗带、退台塔冠、屋顶水箱与天线）、中央 2×2「长绿廊」（草地、镜池、十字步道、体素树、凉亭）。全部确定性整数 hash |
| `VoxelCore` 破坏 | `StructureSolver`（地基 BFS、细连接断裂、悬挑上限、可选超载连锁）、`DestructionSim`（爆炸/删除、改动区域排队、预兆绝对超时、碎块下落与压实沉积、看门狗、O(1) 悬空报告、调试分块状态、revision 版本号）、`Disaster` 10 种灾难共用破坏系统 |
| `Renderer` | **全部分块合批成 1 个顶点缓冲、1 次 draw call**；增量重建（只重建变化分块及邻居）；深度缓冲、方向光 + 半球环境光、程序化 10 cm 体素格线、距离雾、ACES、调试视图分块着色 |
| `App` | 第一人称相机、左下摇杆、右侧滑动转视角、升降/加速/重置、准星与统计 HUD；工具菜单（大锤 / 遥控炸药 / 火箭筒 / 拆楼铁球）+「发射」射线命中、灾难菜单、调试视图开关 |
| 输入 | 手柄（`GCController` 左右摇杆、A/B 升降）、鼠标 / 触控板指针（`GCMouse`）、键盘（WASD / 空格 / Q / Shift）；方向约定统一由 `VoxelCore.FirstPersonCore` 定义并有回归测试 |

无头实测（`swift run -c release voxel-report`）：

```
格栅湾 Gridhaven · 场景统计
体素数 108121 · 分块数 379 · 合并后四边形 24536 · 顶点 147216
合并比 26.4x · 初始悬空体素 0   ← 一进去不塌的硬门禁
生成耗时 10 ms · 支撑求解 72 ms · 网格生成 187 ms   （启动合计约 270 ms）
悬挑上限扫描：8→4260 悬空、12→756、16→0、18→0、20→0、24→0、28→0
城市破坏灵敏度（拆楼铁球级）：16→13 组坍塌碎块、18 以上→0 组（故定 16）
破坏核心冒烟：悬空体素 0，悬空碎块 0，卡死预兆 0，收敛=true
```

## 验证清单

- [x] `VoxelCore` 无头测试 **49 项全绿**（分块、贪心合并、方向约定、6 类坍塌场景、10 种灾难、看门狗、确定性，以及新增 10 项城市门禁）
- [x] **城市初始 100% 稳定**：`solve` 后悬空体素 0；`DestructionSim` 空跑 120 帧后无碎块、无悬空、`revision` 保持 0（静止帧零开销）
- [x] **主动破坏仍能坍塌**：大威力爆炸产生 13 组碎块，`drain` 后收敛 clean（没有把玩法「修没了」）
- [x] 规模在流畅预算内：体素 < 13 万、分块 < 450、四边形 < 4 万（测试断言）
- [x] 城市确定性、四种以上天际线高度、六种原创材质齐备
- [x] 6 类场景 drain 后无悬空体素 / 碎块 / 卡死预兆
- [x] 10 种灾难单独与叠加后均收敛 clean
- [x] Metal 着色器编译进 `default.metallib`；`xcodebuild archive` 未签名归档成功、IPA 结构校验通过
- [x] `v0.1.2` 修复左右反向；`v0.2.0` 一次性加入破坏玩法
- [ ] **`v0.3.0` 真机侧载：确认城市观感、静止时帧率、破坏坍塌手感**（需要你的反馈）

阶段 0（流水线 + 真机旋转方块）、阶段 1（场景 / 第一人称）已通过真机确认。

## 真机操作

- **左摇杆**移动、**右侧滑动**转视角、**右下 ↑/↓** 升降、**⇧** 加速、**重置**回出生点并重建城市。
- **工具菜单**选大锤 / 遥控炸药 / 火箭筒 / 拆楼铁球，点**「发射」**：沿准星射线炸中**最近的实体素**（不再固定 10 米），承重系统会连锁坍塌。想看整栋楼塌，用「拆楼铁球」打底部承重柱，或叠加几次爆破。
- **灾难菜单**选择地震、龙卷风、陨石雨、火灾、天坑、火山、海啸，以及黑洞 / 轨道激光 / 原创巨型怪兽彩蛋。
- **调试**按钮切换按颜色显示支撑状态（绿=已支撑、黄=预兆、红=悬空、蓝=休眠），HUD 显示悬空体素、活动碎块、日志条数；「绘制」应恒为 **1**。
- **手柄**：左摇杆移动、右摇杆转视角、A 上升、B 下降。**键鼠**：WASD、空格 / Q 升降、Shift 加速、指针移动转视角。
- 相机仍是**自由飞行**（无重力、无碰撞）：刚体物理按流程留到 Jolt 可集成性验证之后。

> 版本说明：`v0.0.1` 是阶段 0 验证应用（bundle id `com.voxelwreck.stage0`）；阶段 1 起固定为 `com.voxelwreck.game`，**直接覆盖安装即可**，不用删旧版。`v0.1.1` 首版、`v0.1.2` 修左右方向、`v0.2.0` 加入破坏玩法、`v0.3.0` 城市地图与流畅性修复。

## 本地复现

```bash
cd VoxelCore
swift test -c release --parallel          # macOS 上正常；Linux 见下方说明
swift run -c release voxel-report         # 场景 / 网格 / 耗时 / 初始稳定性 / 破坏灵敏度
```

> Linux 的 Swift 6.0.3 corelibs-xctest 有调度缺陷：串行模式跑完耗时用例后卡在 `XCTWaiter.wait`，用例较多时 `--parallel` 的 worker 也会卡在 `ppoll`，偶发某个用例超时（单独复跑即通过）。这是工具链问题，与本包代码无关（一个完全无关的最小 XCTest 包同样复现）。本地逐用例独立进程验证：`./.build/x86_64-unknown-linux-gnu/release/VoxelCorePackageTests.xctest VoxelCoreTests.CityTests/<用例名>`，退出码与失败断言都正确；CI 用 macOS runner 的原生 XCTest，不存在该缺陷。

macOS 上生成工程并构建：

```bash
brew install xcodegen
cd App && xcodegen generate
xcodebuild archive -project VoxelWreck.xcodeproj -scheme VoxelWreck \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath build/VoxelWreck.xcarchive CODE_SIGNING_ALLOWED=NO
mkdir -p build/Payload
cp -R build/VoxelWreck.xcarchive/Products/Applications/VoxelWreck.app build/Payload/
(cd build && zip -qry VoxelWreck-unsigned.ipa Payload)
```

## 安装未签名 IPA

下载地址：<https://github.com/protsmantequila-art/voxel-wreck/releases/download/v0.3.0/VoxelWreck-unsigned.ipa>（发布页：<https://github.com/protsmantequila-art/voxel-wreck/releases/tag/v0.3.0>）

IPA 是**未签名**的，iPadOS 不允许直接安装，必须先侧载或自签名。以下任选一种：

### 方式一：AltStore（推荐）

1. 在电脑上安装 AltServer：<https://altstore.io>
2. 用数据线把 iPad 连接到电脑，在 iPad 上点「信任此电脑」。
3. AltServer 菜单 → Install AltStore → 选你的 iPad，输入**你自己的 Apple ID**（只在本机用于签名，不会上传到本项目）。
4. 把下载的 `VoxelWreck-unsigned.ipa` 传到 iPad（隔空投送 / 文件 App / 网盘均可）。
5. AltStore → My Apps → 左上角「+」→ 选择该 IPA → 等待签名完成并安装。
6. 首次启动：iPad「设置 → 通用 → VPN 与设备管理」→ 找到你的开发者证书 → 信任。

### 方式二：SideStore（可脱离电脑续签）

1. 按 <https://sidestore.io> 的说明安装 SideStore（需先准备一个用于续签的本地服务/配对文件）。
2. 在 SideStore 里导入 IPA 并签名安装。
3. 同样到「设置 → 通用 → VPN 与设备管理」信任证书。

### 方式三：Sideloadly

1. 下载 <https://sideloadly.io>，用数据线连接 iPad。
2. 拖入 IPA，填入自己的 Apple ID，点 Start。
3. 安装后到「设置 → 通用 → VPN 与设备管理」信任证书。

### 注意事项

- 免费 Apple ID 签名的应用 **7 天后会过期**，需要用 AltStore / SideStore 重新签名（同一 Wi-Fi 下可自动续签）。这是 Apple 的限制，与本项目无关。
- 免费 Apple ID 同时最多签 3 个应用，装满时需先删掉一个。
- 侧载工具需要你在自己电脑上操作，**本项目不收集也不需要你的 Apple ID 或密码**。

## Jolt Physics 集成评估（先说清楚）

需求指定刚体物理优先用 Jolt Physics，不手写求解器。阶段 0 已做一次可行性核查，结论是**可行，但有明确工作量**：

**有利证据**
- Jolt 官方 `Build/` 提供 `cmake_xcode_ios.sh`，用 CMake 3.23+ 生成 iOS Xcode 工程；其 CMakeLists 对 iOS 已有特殊处理（模拟器 x86_64 追加 `-msse4.2 -mpopcnt`）。
- 官方注明 iOS 脚本「因未配置代码签名只能在模拟器运行」——这与本项目的**未签名归档 + 侧载**流程不冲突，我们本来就不做开发者签名。
- 已有第三方把 Jolt 5.4.0 预编译成 `Jolt.xcframework`（iOS/macOS/tvOS/visionOS，含 device 与 simulator 切片，MIT 许可），可作为 CI 构建失败时的备选路径。

**实际困难**
- 沙箱是 **Linux，没有 Xcode / Apple SDK**，无法在本机编译或验证 Objective-C++、iOS 静态库、Swift 与 C++ 的桥接，只能靠 macOS runner 迭代，每轮约 3 分钟（当日甚至出现 runner 长时间排队）。
- **Swift 不能直接调用 Jolt 的 C++ 类**（即使是预编译 XCFramework 也只暴露 C++ API）。必须写一层 C 接口 + Objective-C++ 实现来桥接，这正是需求里「薄 C 或 Objective-C++ 封装」的含义，不是可选项。
- 需要把 Jolt 源码或 XCFramework 纳入 XcodeGen 工程（或 SwiftPM 依赖），并让 CMake 产物与 `xcodebuild archive` 的 arm64 切片对齐；C++17、异常/RTTI、架构切片在 CI 上首次可能失败。
- Jolt 的 `PhysicsSystem` 是多线程 + 确定性模拟，与本项目「每 0.5 秒扫描的看门狗」「体素删除时同步更新碰撞体」需要在同一线程序上协调，避免与 Jolt 的 job system 竞争。

**计划**：当前碎块用确定性离散体素步进（不是刚体求解器），已保证不卡半空。**引入 Jolt 之前先做一次可集成性验证**——在 CI 上编译 Jolt、跑一个最小刚体下落测试、确认 C 封装能从 Swift 调用，并把结果如实报告。若确实不通，第一时间告知并给出备选（含上面那个 XCFramework 路径），不会用占位内容冒充。

## 已知限制与未完成（如实列出）

- **人物与军队未实现**：体素平民 / 步兵、布娃娃、坦克、武装直升机、军队状态机、追击射击、30 人同屏与降级。
- **音效未实现**：钢铁呻吟、掉灰、裂缝扩展、低频轰鸣、混凝土崩裂、玻璃雨、远处声音延迟等分层音效（后续全部程序合成）；镜头震动、慢动作、自由视角、坍塌回放也未做。
- **画质档未实现**：阴影贴图、SSAO、Bloom、MetalFX 超分、M5 硬件光追软阴影 / AO / 反射、粉尘火花碎屑 GPU 粒子、调试面板调参。当前只有方向光 + 半球环境光 + 体素格线 + 距离雾 + ACES。
- **玩法系统未实现**：限时定向爆破、军队来袭、拆除率 / 炸药用量 / 附带损伤评星、解锁工具与建筑、一键重置以外的模式切换。
- **材质细节未实现**：混凝土裂开露弯曲钢筋、玻璃爆碎、木头劈成长条、砖块散落、贴地尘浪缓慢沉降、油桶 / 水管 / 电线连锁；灾难只有破坏效果，没有简化水面渲染与人物反应。
- **城市是游戏化比例**：城区约 14.4 m × 14.4 m、楼高 4.5~12.6 m，是「模型城市」而非真实尺度；没有地形起伏、河流、桥梁与远景 LOD。
- 刚体物理（Jolt）、人物碰撞与重力尚未接入，相机仍是自由飞行。
- 手柄 / 键鼠 / 触控板代码在 macOS runner 上可编译，但真机设备兼容性未逐项实测。
- 上一轮自写求解器的 P0 成果保留在 `legacy/p0-solver` 分支。

## 流程

每阶段交付可运行的 IPA，等真机反馈后再继续（本轮按你的要求一次性把地图、稳定性与流畅性做完）：

0. 流水线验证 ✅ → 1. 体素场景与第一人称 ✅ → 2. 破坏 / 爆炸 / 承重坍塌 ✅ → 3. **格栅湾城市地图 + 流畅性修复（当前，等真机反馈）** → 4. 平民、步兵 → 5. 坦克、直升机、军队关卡 → 6. 灾难第一批打磨 → 7. 画质与音效、评星 → 8. 灾难第二批、海啸、彩蛋
