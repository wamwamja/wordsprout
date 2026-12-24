# 发布词芽

[WordSprout Release](https://github.com/wamwamja/wordsprout/actions/workflows/release.yml) 在 GitHub 收到形如 `v1.6.4` 的新标签后运行。手动选择 **Run workflow** 可以先构建和签名，手动运行不会发布 Release。每个版本段最多三位数字，主版本至少为 1。请使用递增版本，不要移动已发布标签。

## 从保留私有历史的本机仓库发布

先运行 `gh auth login` 登录有写权限的账号。首次设置时执行 `git remote add --no-tags github https://github.com/wamwamja/wordsprout.git`。保留原有的 `origin`。本机已提交的源码会公开，请先核对改动和敏感信息。

1. 更新 `CHANGELOG.md`。可运行 `python3 scripts/release/version.py v1.6.5` 同步本地版本并提交，流水线也会按标签设置所有版本号。
2. 在干净的工作区运行 `scripts/release/github.sh v1.6.5`（示例版本）。脚本用 GitHub 隐私邮箱在公开历史上创建当前源码快照，并将公开分支和标签一起推送。只同步代码可用 `scripts/release/github.sh --sync`。
3. 在 Actions 页面检查五项构建。签名和校验全部通过后，前往 [Releases](https://github.com/wamwamja/wordsprout/releases) 下载。

脚本仅复制当前提交中的文件，原有提交和作者邮箱留在本地与 Gitee。不要从含有私人历史的分支直接推送标签到 GitHub。首次发布到已有公开仓库或公开分支被其他人更新时，脚本会停止。核对并合并远端变更后，运行 `git fetch github main` 并确认 `git diff FETCH_HEAD HEAD` 符合预期，再用 `git update-ref refs/wordsprout/public FETCH_HEAD` 记录已核对的公开基线。

## 从独立的 GitHub 克隆发布

在公开仓库的克隆里提交更改并推送 main，再运行 `git tag v1.6.5` 和 `git push origin v1.6.5`。请让流水线创建 Release，避免预先创建同名 Release。

## 产物和签名

流水线构建 macOS、Windows x64 桌面版、Android arm64 手机、Android TV 和 Windows x64 同步服务。Android 版本号为主版本 × 1000000 + 次版本 × 1000 + 修订号。macOS 使用临时签名且未公证，Windows 包未做 Authenticode 签名。

两个 APK 在独立的打包任务内使用同一把专用密钥重新签名，校验签名指纹、版本和对齐。分平台的中间产物仅供构建排查，请下载最后的 `WordSprout-版本号` 汇总产物或 Release。下载五个文件和 `SHA256SUMS.txt` 后，在同一目录运行 `shasum -a 256 -c SHA256SUMS.txt`。

维护者在仓库的 Actions Secrets 中保存 `ANDROID_KEYSTORE_BASE64`（PKCS12 文件的 Base64 编码）和 `ANDROID_KEYSTORE_PASSWORD`（密钥库与条目使用相同密码），别名为 `wordsprout`。请妥善离线备份，切勿提交密钥或密码。替换签名会影响已安装用户的覆盖升级。仅发布经过审查的代码，尤其要检查工作流的修改。

## 构建中断时

- 在 Actions 中打开对应标签的运行记录。若 Mac 任务未分配到运行器，等待该轮结束后选择 **Re-run failed jobs**。可用仓库变量 `MACOS_RUNNER` 指定可用的标准 macOS 运行器。默认使用 `macos-26-intel`，产物仍覆盖两个架构。
- Android 下载依赖时遇到限流或临时网络异常，当前主分支的工作流会退避重试两次。v1.6.4 标签上的旧工作流需手动重试失败任务。重跑沿用原标签的配置。
- 若签名校验失败，核对两个 Secret、密钥别名和工作流里的证书 SHA-256。不要用调试密钥代替或跳过校验。
- 若上传中断，先检查 Releases 是否已有同名草稿及部分附件。避免覆盖已公开的版本。需要改动源码时发布新版本。
