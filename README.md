# VoxelWreck

原创体素破坏沙盒游戏，目标平台 iPad Pro M5 / iPadOS 27。**当前交付 `v0.2.0`：一次性包含阶段 1 的左右方向修复与阶段 2 的破坏 / 承重坍塌玩法**，不再为零碎修复分批下载。

名称、美术、关卡、音效均为原创；不使用任何受版权保护的素材，音效后续全部程序合成。

## 技术方案（5 行）

1. `VoxelCore` 是纯 Swift 包，不依赖 Metal：分块体素存储、参数化建筑生成、贪心合并网格、6 邻接连通性与承重求解、破坏/灾难模拟，可在 Linux / CI 无头测试；`Renderer`(Metal)、`Game`、`App` 分模块。
2. 场景由 10 cm 体素构成，分块（16³）稀疏存储；跨块邻居查询保证块间不出现重复面或缝隙，网格按块上传并逐块**增量重建**（只重建内容变化的分块及其邻居）。
3. 物理层按需求**优先 Jolt Physics**（薄 C / Objective-C++ 封装），不手写求解器；进入刚体物理阶段前先做可集成性验证，结论见下方专节。当前碎块下落是确定性离散体素步进，不是刚体求解器。
4. 打包：XcodeGen `project.yml` → GitHub Actions macOS runner（测试门禁 → `CODE_SIGNING_ALLOWED=NO` 归档 → `Payload` 压成未签名 IPA → 发布 Release）。
5. 架构从第一天防「坍塌卡半空」：支撑只来自地基、细连接断裂、悬挑上限、超载连锁、预兆绝对超时、每 0.5 秒看门狗、调试视图与 6 类自动化测试已落地，悬空测试不过不进入下一步。

## 当前实现

| 模块 | 内容 |
| --- | --- |
| `VoxelCore` | `Material` 原创配色、`VoxelWorld` 稀疏分块、`BuildingSpec`/`StageScene` 参数化 8 层测试楼 + 砖木附楼、`GreedyMesh` 三轴贪心合并 |
| `VoxelCore` 破坏 | `StructureSolver`（地基 BFS、细连接断裂、悬挑上限、荷载超载连锁）、`DestructionSim`（爆炸/删除、改动区域排队、预兆绝对超时、碎块下落与压实沉积、每 0.5 秒看门狗、悬空报告、调试分块状态、可导出日志）、`Disaster` 10 种灾难共用破坏系统 |
| `Renderer` | 逐分块 Metal 绘制、深度缓冲、方向光 + 半球环境光、程序化 10 cm 体素格线、距离雾、ACES、调试视图分块着色 |
| `App` | 第一人称相机、左下摇杆、右侧滑动转视角、升降/加速/重置、准星与统计 HUD；工具菜单（大锤 / 遥控炸药 / 火箭筒 / 拆楼铁球）+「发射」、灾难菜单、调试视图开关 |
| 输入 | 手柄（`GCController` 左右摇杆、A/B 升降）、鼠标 / 触控板指针（`GCMouse`）、键盘（WASD / 空格 / Q / Shift）；方向约定统一由 `VoxelCore.FirstPersonCore` 定义并有回归测试 |

无头实测（`swift run -c release voxel-report`）：

```
体素数 203442 · 分块数 299 · 合并后四边形 5032 · 顶点 30192
朴素面数 1220652 · 贪心合并比 242.6x
破坏核心冒烟：悬空体素 0，悬空碎块 0，卡死预兆 0，收敛=true
```

## 验证清单

- [x] `VoxelCore` 无头测试 **40 项全绿**（贪心合并、方向约定、6 类坍塌场景、灾难、看门狗、确定性）
- [x] 6 类场景（炸柱子、炸地基、削成独脚、斜切、连锁爆炸、碎块堆叠）drain 后无悬空体素 / 碎块 / 卡死预兆
- [x] 10 种灾难单独与叠加后均收敛 clean；灾难挖穿地基时沉积补回地面材质，避免反复悬空
- [x] 参数化 8 层测试楼可在 Linux / macOS 确定性生成
- [x] Metal 着色器编译进 `default.metallib`；`xcodebuild archive` 未签名归档成功、IPA 结构校验通过
- [x] `v0.1.2` 代码修复左右反向（右滑转视角、摇杆左右、A/D、手柄右摇杆、鼠标），方向约定抽到 `VoxelCore` 并加回归测试
- [ ] **`v0.2.0` 真机侧载：确认左右方向正确、工具破坏与坍塌表现、帧率**（需要你的反馈）

阶段 0（流水线 + 真机旋转方块）、阶段 1（场景 / 第一人称）已通过真机确认。

## 真机操作

- **左摇杆**移动、**右侧滑动**转视角、**右下 ↑/↓** 升降、**⇧** 加速、**重置**回出生点并重建场景。
- **工具菜单**选大锤 / 遥控炸药 / 火箭筒 / 拆楼铁球，点**「发射」**朝准星前方 10 m 破坏，承重系统会连锁坍塌。
- **灾难菜单**选择地震、龙卷风、陨石雨、火灾、天坑、火山、海啸，以及黑洞 / 轨道激光 / 原创巨型怪兽彩蛋。
- **调试**按钮切换按颜色显示支撑状态（绿=已支撑、黄=预兆、红=悬空、蓝=休眠），HUD 显示悬空体素、活动碎块、日志条数。
- **手柄**：左摇杆移动、右摇杆转视角、A 上升、B 下降。**键鼠**：WASD、空格 / Q 升降、Shift 加速、指针移动转视角。
- 相机仍是**自由飞行**（无重力、无碰撞）：刚体物理按流程留到 Jolt 可集成性验证之后。

> 版本说明：`v0.0.1` 是阶段 0 验证应用（bundle id `com.voxelwreck.stage0`）；阶段 1 起固定为 `com.voxelwreck.game`，可直接覆盖安装，阶段 0 那个可以删掉。`v0.1.1` 是首版，`v0.1.2` 修左右方向，`v0.2.0` 一次性加入破坏玩法。

## 本地复现

```bash
cd VoxelCore
swift test -c release --parallel          # macOS 上正常；Linux 见下方说明
swift run -c release voxel-report         # 输出场景 / 网格 / 破坏核心统计
```

> Linux 的 Swift 6.0.3 corelibs-xctest 有调度缺陷：串行模式跑完耗时用例后卡在 `XCTWaiter.wait`，用例较多时 `--parallel` 的 worker 也会卡在 `ppoll`。这是工具链问题，与本包代码无关（一个完全无关的最小 XCTest 包同样复现）。本地逐用例独立进程验证：`./.build/x86_64-unknown-linux-gnu/release/VoxelCorePackageTests.xctest VoxelCoreTests.DestructionTests/<用例名>`，退出码与失败断言都正确；CI 用 macOS runner 的原生 XCTest，不存在该缺陷。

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

下载地址：<https://github.com/protsmantequila-art/voxel-wreck/releases/download/v0.2.0/VoxelWreck-unsigned.ipa>（发布页：<https://github.com/protsmantequila-art/voxel-wreck/releases/tag/v0.2.0>）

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
- 刚体物理（Jolt）、人物碰撞与重力尚未接入，相机仍是自由飞行。
- 手柄 / 键鼠 / 触控板代码在 macOS runner 上可编译，但真机设备兼容性未逐项实测。
- 上一轮自写求解器的 P0 成果保留在 `legacy/p0-solver` 分支。

## 流程

每阶段交付可运行的 IPA，等真机反馈后再继续（本轮按你的要求一次性合并了阶段 1 修复与阶段 2 玩法）：

0. 流水线验证 ✅ → 1. 体素场景与第一人称 ✅ → 2. 破坏 / 爆炸 / 承重坍塌（当前，等真机反馈）→ 3. 平民、步兵 → 4. 坦克、直升机、军队关卡 → 5. 灾难第一批打磨 → 6. 画质与音效、评星 → 7. 灾难第二批、海啸、彩蛋
