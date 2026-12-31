# Runbook 索引

Crush 的动手操作手册。面向「照着敲就能跑通」的读者，每篇只讲一件事，
结论均来自本机实测（记录实测时间与环境），不复述官方文档。

| 文件 | 主题 | 什么时候看 |
|---|---|---|
| [01-构建二进制文件.md](01-构建二进制文件.md) | 从零构建出可执行的 `crush`（task / go build / go install 三条路径） | 首次拿到源码、想改代码后跑自己的二进制 |
| [02-启动失败排查.md](02-启动失败排查.md) | 二进制跑了但起不来：报错文案、退出码、TUI 无终端、macOS 杀进程 | 输入 `crush` 后出现 `Crush crashed`、`killed`、空白屏 |

## 约定

- 所有路径相对于仓库根目录（`go.mod` 所在目录）。
- 「实测」均标注 `darwin/arm64`、Go 版本与命令实际输出，未实测的推断明确写「推断」。
- 二进制产物名固定为 `crush`（Linux/其他平台相同；Windows 会带 `.exe`）。

## 通用前置

```bash
# 确认工具链
go version              # 需要 go1.27.x（go.mod 要求）
git --version
which task              # 可选，缺了直接 go build 也行
```

| 工具 | 必需 | 作用 | 没有时的替代 |
|---|---|---|---|
| Go 1.27+ | 是 | 编译 | — |
| git | 是 | 取版本号（`git describe`） | 版本号退化为 `devel` |
| go-task (`task`) | 否 | 封装 build/run/dev 等 | 手写 `go build` |
| gofumpt | 否 | 格式化 | `goimports` 或 `gofmt` |
