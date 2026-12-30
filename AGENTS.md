# Tinytune

- 按改动范围查代码和测试。产品行为查 [PRD](docs/prd.md) 对应 R 编号，交互查 [UI](docs/ui-design.md) 对应 S 编号。仅发布或追溯故障时查[路线图](docs/roadmap.md)和相关历史小节。
- 原生 App 离线、只读引用音乐。未经明确授权不改动真实曲库、私有配置、签名资料、交付包或验收证据。手工维护曲库、补词或转简体前必读[曲库操作](docs/library-operations.md)，按用户明确指定的范围执行。工作台开发按需查[模块说明](tools/LyricsWorkbench/README.md)。

## 验证

- 每次构建及会编译的测试、预览前先确认目标目录可重建且空闲，定向清理上轮产物与编译缓存。使用固定目录，禁止全仓清理。保护未提交修改与其他任务，收尾核对范围和占用，清掉独立临时产物。
- 原生用 `scripts/check.sh [目标]`，Web 用工作台包脚本。Mac 独立 Debug 仅覆盖 `TINYTUNE_MACOS_BUNDLE_IDENTIFIER`。全局改 Bundle ID 曾导致资源包冲突、封面丢失。

## Git

- 提交、推送、改写历史分别需要用户明确要求。提交前核对状态，只暂存同一逻辑目的的文件，不带入第三方素材、凭据或用户数据。复核 `git diff --cached` 和 `git diff --cached --check`，保留补丁有效上下文。
- 用 `git -c core.hooksPath=.githooks commit`。标题用中文祈使句，正文用中文说明原因、变化、影响和本轮实际命令、结果与未验收项。未跑写“未执行”。提交后复查工作树，报告编号和剩余改动。
