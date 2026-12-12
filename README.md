# VoxelWreck

原创体素破坏沙盒游戏，目标平台 iPad Pro M5 / iPadOS 27。**当前处于阶段 1：体素场景、第一人称移动、基础渲染**。阶段 0 的最小 Metal 应用已打通 CI 与侧载安装链路并经真机确认可运行；按流程「每阶段交付可运行的 IPA，等真机反馈后再继续」。

名称、美术、关卡、音效均为原创；不使用任何受版权保护的素材，音效后续全部程序合成。

## 技术方案（5 行）

1. `VoxelCore` 是纯 Swift 包，不依赖 Metal：分块体素存储、参数化建筑生成、贪心合并网格，可在 Linux / CI 无头测试；`Renderer`(Metal)、`Game`、`App` 分模块。
2. 场景由 10 cm 体素构成，分块（16³）稀疏存储；跨块邻居查询保证块间不出现重复面或缝隙，网格按块上传并逐块绘制。
3. 物理层按需求**优先 Jolt Physics**（薄 C / Objective-C++ 封装），不手写求解器；进入阶段 2 前先做可集成性验证，结论见下方专节。
4. 打包：XcodeGen `project.yml` → GitHub Actions macos-15（测试门禁 → `CODE_SIGNING_ALLOWED=NO` 归档 → `Payload` 压成未签名 IPA → 发布 Release）。
5. 架构从第一天防「坍塌卡半空」：连通性、承重、结构分块、看门狗、调试视图与自动化测试在阶段 2 一次性按需求落地，届时以悬空测试为硬门禁。

## 当前实现

| 模块 | 阶段 1 内容 |
| --- | --- |
| `VoxelCore` | `Material`（木 / 砖 / 混凝土 / 钢筋 / 玻璃原创配色）、`VoxelWorld`（稀疏分块、跨块读写、O(1) 实体素计数）、`BuildingSpec`/`StageScene`（参数化 8 层测试楼 + 砖木附楼 + 地面道路）、`GreedyMesh`（三轴正负面掩码 + 最大矩形合并） |
| `Renderer` | Metal 分块光栅化、深度缓冲、方向光 + 半球环境光、程序化 10 cm 体素格线、距离雾、ACES |
| `App` | 第一人称相机、左下虚拟摇杆、右侧滑动转视角、升降 / 加速 / 重置按钮、HUD（FPS / 帧耗时 / 分辨率 / 顶点 / 绘制次数 / 体素 / 分块 / 位置）、准星 |
| 输入 | 触控手柄（`GCController` 左右摇杆、A/B 升降）、鼠标 / 触控板指针（`GCMouse`）、键盘（WASD / 空格 / Q / Shift，走 UIKit presses 事件）；方向约定统一由 `VoxelCore.FirstPersonCore` 定义并有回归测试 |

无头实测数据（`swift run -c release voxel-report`，Linux 与 CI 一致）：

```
体素数 177608 · 分块数 299 · 合并后四边形 4983 · 顶点 29898
朴素面数 1065648 · 贪心合并比 213.9x
```

## 阶段 1 验证清单

- [x] `VoxelCore` 无头测试 25 项全绿（含合并正确性、单位法线、确定性、跨块无内部面、场景材质齐备、合并比，以及第一人称左右方向约定回归）
- [x] 参数化 8 层测试楼可在 Linux / macOS 确定性生成
- [x] 贪心合并网格规模 < 朴素面数的 1/20
- [x] Metal 着色器在 macOS runner 上编译进 `default.metallib`
- [x] `xcodebuild archive` 未签名归档成功、IPA 结构校验通过（arm64 Mach-O、`default.metallib`、iOS 17、`com.voxelwreck.game`）
- [x] GitHub Release 已发布；当日 macOS runner 队列与 artifact 服务多次超时 / 排队取消，资产由已成功的 CI 构建产物直接发布
- [x] `v0.1.2` 修复真机反馈的左右反向（右滑转视角、摇杆左右、A/D、手柄右摇杆、鼠标），方向约定抽到 `VoxelCore` 并加回归测试
- [ ] **真机侧载安装，确认第一人称移动与视角操作手感**（需要你的反馈）

阶段 0 已全部通过（含真机看到旋转体素方块与帧率）。

## 真机操作

- **左摇杆**：前后左右移动；**右侧滑动**：转视角；**右下 ↑/↓**：升降；**⇧**：按住加速；**重置**：回到出生点。
- **手柄**：左摇杆移动、右摇杆转视角、A 上升、B 下降。
- **键鼠**：WASD 移动、空格上升、Q 下降、Shift 加速、鼠标 / 触控板移动转视角。
- 阶段 1 的相机是**自由飞行**（无重力、无碰撞）：为了先验证场景与渲染，人物碰撞与刚体物理按流程留到阶段 2。

> 版本说明：`v0.0.1` 是阶段 0 验证应用（bundle id `com.voxelwreck.stage0`）；阶段 1 起 bundle id 固定为 `com.voxelwreck.game`，后续阶段可直接覆盖安装。阶段 0 那个应用可以删掉。`v0.1.1` 是真机首版，`v0.1.2` 修复了左右方向反转，直接覆盖安装即可。

## 本地复现

```bash
cd VoxelCore
swift test -c release --parallel          # macOS 上正常；Linux 见下方说明
swift run -c release voxel-report         # 输出场景 / 网格统计
```

> Linux 的 Swift 6.0.3 corelibs-xctest 有调度缺陷：串行模式跑完耗时用例后卡在 `XCTWaiter.wait`，用例较多时 `--parallel` 的 worker 也会卡在 `ppoll`。这是工具链问题，与本包代码无关（一个完全无关的最小 XCTest 包同样复现）。本地逐用例独立进程验证：`./.build/x86_64-unknown-linux-gnu/release/VoxelCorePackageTests.xctest VoxelCoreTests.Stage1Tests/<用例名>`，退出码与失败断言都正确；CI 用 macOS runner 的原生 XCTest，不存在该缺陷。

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

下载地址：<https://github.com/protsmantequila-art/voxel-wreck/releases/download/v0.1.2/VoxelWreck-unsigned.ipa>（发布页：<https://github.com/protsmantequila-art/voxel-wreck/releases/tag/v0.1.2>）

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
- 沙箱是 **Linux，没有 Xcode / Apple SDK**，无法在本机编译或验证 Objective-C++、iOS 静态库、Swift 与 C++ 的桥接，只能靠 macOS runner 迭代，每轮约 3 分钟。
- **Swift 不能直接调用 Jolt 的 C++ 类**（即使是预编译 XCFramework 也只暴露 C++ API）。必须写一层 C 接口 + Objective-C++ 实现来桥接，这正是需求里「薄 C 或 Objective-C++ 封装」的含义，不是可选项。
- 需要把 Jolt 源码或 XCFramework 纳入 XcodeGen 工程（或 SwiftPM 依赖），并让 CMake 产物与 `xcodebuild archive` 的 arm64 切片对齐；C++17、异常/RTTI、架构切片在 CI 上首次可能失败。
- Jolt 的 `PhysicsSystem` 是多线程 + 确定性模拟，与本项目「每 0.5 秒扫描的看门狗」「体素删除时同步更新碰撞体」需要在同一线程序上协调，避免与 Jolt 的 job system 竞争。

**计划**：阶段 0 与阶段 1 不涉及刚体物理。**进入阶段 2 之前先做一次可集成性验证**——在 CI 上编译 Jolt、跑一个最小刚体下落测试、确认 C 封装能从 Swift 调用，并把结果如实报告。若确实不通，第一时间告知并给出备选（含上面那个 XCFramework 路径），不会用占位内容冒充。

## 已知限制与未完成（如实列出）

- **阶段 1 还不是可破坏的游戏**：没有破坏、爆炸、承重、坍塌、工具、人物、灾难、音效、评星、模式，也没有碰撞与重力。
- 6 邻接连通性、支撑只来自地基、细连接断裂、悬挑上限、荷载连锁、预兆超时、体素精确复合盒、真实质心、休眠/唤醒、看门狗、调试视图、6 类自动化测试都在**阶段 2**，尚未实现。
- 画质：阴影贴图、SSAO、Bloom、MetalFX 超分、M5 硬件光追、粒子系统均未实现；当前只有方向光 + 半球环境光 + 体素格线 + 距离雾 + ACES。
- 音效尚未开始，后续全部程序合成，不使用任何受版权保护的素材。
- 手柄 / 键鼠 / 触控板代码在 macOS runner 上可编译，但**真机上的实际手感与设备兼容性未实测**，需要你的反馈。
- 上一轮自写求解器的 P0 成果保留在 `legacy/p0-solver` 分支，本轮按架构要求从零重做。

## 流程

每阶段交付可运行的 IPA，等真机反馈后再继续：

0. 流水线验证 ✅ → 1. 体素场景与第一人称（当前，等真机反馈）→ 2. 破坏/爆炸/承重坍塌（含全部自动化测试与调试视图，悬空测试不过不进入下一步）→ 3. 平民、步兵 → 4. 坦克、直升机、军队关卡 → 5. 灾难第一批 → 6. 画质与音效打磨、评星 → 7. 灾难第二批、海啸、彩蛋
