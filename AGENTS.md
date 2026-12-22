# AGENTS.md — MoneyUp 仓库硬红线

在本仓库执行任何研发、测试与 iOS 发布任务时，必须严格遵守以下 6 条硬红线：

1. 发布一律 `MANUAL` 模式，只提交已验证的 TestFlight build；
2. 有必现崩溃或必现 bug 的 build 严禁进 TestFlight 或 App Store；
3. 严禁直推 `main`、严禁 `force-push`，任何文件修改前必须先切新分支并校验 `git branch --show-current` 不是 `main`，所有改动必须走 PR 且 CI 全绿经审核后合并；
4. 所有 Apple 合规/年龄分级/地区申报提交前必须经 Wen Kang 确认；
5. 每次汇报必须附命令原文、CI 链接或截图证据，并附“未验证”清单（无直接命令输出或链接的事一律不得标为“已完成”）；
6. 同一报错最多重试 2 次即熔断汇报。
