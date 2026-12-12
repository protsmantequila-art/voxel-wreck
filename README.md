# VoxelWreck

原创体素破坏沙盒游戏，目标平台 iPad Pro M5 / iPadOS 27。**当前处于阶段 0：流水线验证**——只包含一个最小 Metal 应用（旋转体素方块 + 帧率显示），用来打通 CI 与侧载安装链路，按流程「验证前不写游戏」。

名称、美术、关卡、音效均为原创；不使用任何受版权保护的素材，音效后续全部程序合成。

## 技术方案

| 模块 | 内容 | 现状 |
| --- | --- | --- |
| `VoxelCore` | 纯 Swift 包，不依赖 Metal：分块体素存储、6 邻接连通性、承重、结构分块，可在 Linux/CI 无头测试 | 阶段 0 只有分块存储骨架 + 3 个测试，用于验证测试门禁 |
| `Renderer` | Metal 分块体素网格（贪心合并）光栅化，阴影贴图、SSAO、Bloom、ACES、MetalFX | 阶段 0 只有最小光栅化管线 + ACES |
| `Game` | 工具、人物、灾难，共用破坏与承重系统 | 未实现 |
| `App` | SwiftUI 界面与输入 | 阶段 0 只有帧率 HUD |

物理层按需求**优先 Jolt Physics**（薄 C / Objective-C++ 封装），不手写求解器。详见下方「Jolt Physics 集成风险」。

打包：XcodeGen `project.yml` → GitHub Actions macos-15（测试门禁 → `CODE_SIGNING_ALLOWED=NO` 归档 → `Payload` 压成未签名 IPA → 发布 Release）。

## 阶段 0 验证清单

- [x] `VoxelCore` 可在 Linux / macOS 无头跑测试（`swift test -c release --parallel`）
- [x] Metal 着色器在 macOS runner 上编译进 `default.metallib`
- [x] `xcodebuild archive` 未签名归档成功
- [x] IPA 包含 `Payload/VoxelWreck.app/VoxelWreck`（arm64）与 `default.metallib`
- [x] GitHub Release 自动发布
- [ ] **真机侧载安装并看到旋转体素方块与帧率**（需要你的反馈）

## 本地复现

```bash
cd VoxelCore && swift test -c release --parallel     # 无头测试，Linux 可跑
```

> 串行模式（不带 `--parallel`）在 Linux 的 Swift 6.0.3 corelibs-xctest 上会挂死：跑完一个耗时用例后，下一个用例卡在 `XCTWaiter.wait`，与本项目代码无关（一个完全无关的最小 XCTest 包同样复现）。`--parallel` 每个用例独立进程，退出码正确传递。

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

下载地址：<https://github.com/protsmantequila-art/voxel-wreck/releases/latest>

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

## 已知限制与未完成

- 阶段 0 **不是游戏**：没有第一人称、没有破坏、没有工具、没有人物、没有灾难、没有音效。按流程「验证前不写游戏」。
- IPA 已在 macOS runner 上完整构建通过，但**尚未在真实 iPad Pro M5 上运行过**；画面、帧率、触控手感、是否崩溃都没有实测数据。
- 网格生成目前只是朴素「外表面剔除」，不是贪心合并；阴影贴图 / SSAO / Bloom / MetalFX / 硬件光追均未实现。
- 音效尚未开始，后续全部程序合成，不使用任何受版权保护的素材。
- 上一轮自写求解器的 P0 成果保留在 `legacy/p0-solver` 分支，本轮按其架构要求从零重做。

## 流程

每阶段交付可运行的 IPA，等真机反馈后再继续：

0. 流水线验证（当前）→ 1. 体素场景与第一人称 → 2. 破坏/爆炸/承重坍塌（含全部自动化测试与调试视图）→ 3. 平民、步兵 → 4. 坦克、直升机、军队关卡 → 5. 灾难第一批 → 6. 画质与音效打磨、评星 → 7. 灾难第二批、海啸、彩蛋
