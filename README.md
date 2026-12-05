# Multica Daemon Runtime (Docker)

在一个独立的 Linux 容器里运行 Multica 守护进程和 Codex，适用于 Apple Silicon（arm64）和 x86_64。宿主机只需要 Docker + Docker Compose v2，不需要安装 Node、Python、Multica CLI 或 Codex。

## 预装环境

| 工具 | 用途 |
| --- | --- |
| Multica CLI 0.14.1 | 连接 Multica、注册 Codex runtime |
| Codex CLI 0.174.0 | 执行 Agent 任务 |
| Node.js 22、npm、pnpm、yarn | 前端和 Node 开发 |
| Python 3、pip、venv、pipx | Python 开发和工具安装 |
| Git、SSH client、curl、jq、ripgrep、build-essential 等 | 常用研发工具 |
| Chromium、Playwright CLI 0.1.25、Agent Skill | 容器内网页操作、截图和测试 |
| 飞书 CLI 1.0.100、官方 Agent Skills | 访问飞书文档、消息、日历等（需单独授权） |
| GitLab CLI glab 1.130.0 (9b430a11f) | GitLab 项目、Issue、Merge Request 等 |

**Ego Lite 限制：** [官方仓库](https://github.com/citrolabs/ego-lite) 说明当前支持 macOS 和 Windows，Linux 尚在路线图上，因此 Docker Linux 容器不能安装官方 Ego Lite。这里使用 Playwright CLI 作为浏览器自动化替代方案；它不支持 Ego Lite 的 Spaces 或直接继承宿主机已登录的浏览器会话。如果必须使用原生 Ego Lite，请使用支持它的独立 macOS/Windows 机器或虚拟机。

## 首次启动

当前 Apple Silicon 镜像已构建成功（约 2.31 GB），首次拉取耗时较长，后续可复用构建缓存。

### 1. 配置 Multica

```bash
cp .env.example .env
```

默认连接 SaaS（`https://api.multica.ai`）。如使用自托管 Multica，请在 `.env` 修改 API 地址。如果服务运行在宿主 Mac 上，使用容器可访问的地址（如 `http://host.docker.internal:8080`），而非 localhost。可选填写 `MULTICA_WORKSPACE` 为工作区 slug，例如 `ip-checking`。

在实际使用的 Multica 实例中进入 Settings → API Tokens 创建个人访问令牌（PAT）；SaaS 用户可使用 [Multica API Tokens](https://multica.ai/settings?tab=tokens)。将其单独保存到本项目的 `secrets/multica-pat` 文件，只包含 token，不要加引号。目录限制宿主机其他用户访问，文件需允许容器内非 root 用户读取：

```bash
mkdir -p secrets
chmod 700 secrets
# 终端输入时不显示 token
bash -c 'read -rsp "Multica PAT: " pat; printf "\n"; printf "%s\n" "$pat" > secrets/multica-pat'
chmod 644 secrets/multica-pat
```

`.env` 和 `secrets/` 已排除在 Git 及镜像构建上下文之外。

### 2. 配置 Codex 模型网关

默认使用宿主 Mac 的 Magpie 网关：

| 配置 | 值 |
| --- | --- |
| Mac 上的服务地址 | `http://127.0.0.1:3425/v1` |
| 容器访问地址 | `http://host.docker.internal:3425/v1` |
| 默认模型 | `codex/gpt-6.2-sol` |
| API 协议 | OpenAI Responses API |

`codex-config.toml` 以只读方式挂载到容器的 `~/.codex/config.toml`，Multica 创建运行任务时会读取这份配置。切换模型或网关时修改该文件中的 `model` 和 `base_url`；需要其他用户级 Codex 设置（例如 MCP）也可编辑此文件。Agent 的 Model 选项留空，使用 Codex 的默认模型。

模型密钥单独保存在 `secrets/model-api-key`，首次部署时创建此文件，启动脚本自动通过 stdin 为 Codex 设置 API Key，不需要再登录 ChatGPT。密钥轮换时替换此文件：

```bash
mkdir -p secrets
chmod 700 secrets
bash -c 'read -rsp "Model API Key: " key; printf "\n"; printf "%s\n" "$key" > secrets/model-api-key'
chmod 644 secrets/model-api-key
```

更新模型配置或密钥后执行 `docker compose up -d --force-recreate`。Mac 上的 Magpie 需保持运行，容器无法用自己的 `127.0.0.1` 访问宿主机网关。

### 3. 一键启动

```bash
docker compose up -d --build
```

```bash
docker compose logs -f daemon
docker compose exec daemon multica --profile container daemon status
docker compose exec daemon multica --profile container runtime list
```

在 Multica 的 Runtimes 页面找到 **Multica Docker** 设备上的 Codex runtime，然后把需要在容器中执行的 Agent 切换到它。此配置本身不会停止或替换 Mac 上已有的 daemon。

## 日常操作

```bash
docker compose exec daemon bash                 # 容器命令行
docker compose restart daemon                   # 重启
docker compose down                             # 停止但保留持久化数据
docker compose up -d                            # 再启动
```

在 `.env` 修改对应版本后运行 `docker compose up -d --build` 更新工具；daemon 自更新已关闭，使用镜像管理工具版本。

### 浏览器自动化

Playwright CLI 在容器中默认以无头模式运行，不依赖宿主浏览器。已为 Codex 安装全局 Skill。示例：

```bash
docker compose exec daemon playwright-cli -s=demo open https://example.com --browser=chromium --persistent
docker compose exec daemon playwright-cli -s=demo snapshot
docker compose exec daemon playwright-cli -s=demo close
```

使用不同的 session name 隔离不同任务。需要长期复用登录态时，可指定容器内自己的浏览器 profile 目录。登录态不自动跨不同浏览器或与宿主机共享。

### 飞书 CLI（可选）

镜像预装官方 `lark-cli`，守护进程启动时将同版本官方 Skills 安装到持久化的 `~/.agents/skills`。未配置飞书也不影响 Multica 与 Codex。

**方案一：App ID + App Secret（推荐长期运行的机器人）**

```bash
cp lark.env.example secrets/lark.env
chmod 600 secrets/lark.env
```

填写飞书开放平台应用「凭证与基础信息」中的 App ID 和 App Secret：

```dotenv
LARK_APP_ID=cli_...
LARK_APP_SECRET=你的应用密钥
LARK_APP_BRAND=feishu
LARK_DEFAULT_AS=bot
```

这两个本项目专用变量用于启动时通过 `lark-cli config init --name multica-runtime --app-secret-stdin` 配置持久化应用身份，CLI 原生负责获取和更新 tenant access token。**App Secret 不是 user_access_token 或 tenant_access_token**，不能直接填进对应 Token 字段。应用必须在开放平台开通所需机器人权限，且拥有目标资源权限。

```bash
docker compose up -d --build
docker compose exec daemon lark-cli whoami
```

**方案二：OAuth 用户授权（访问个人资源）**

不配置外部 Token；可以复用上述应用配置后按需授权，或者在没有 `secrets/lark.env` 时手动配置应用：

```bash
docker compose exec daemon lark-cli config init
docker compose exec daemon lark-cli auth login --domain docs,drive,im
docker compose exec daemon lark-cli auth status --verify
```

在 Mac 上打开 CLI 输出的授权页面完成操作，根据业务选择所需权限域。登录和配置持久化在 Home volume；应用允许 refresh token 时，CLI 支持自动续期。明确以用户身份调用时使用 `--as user`。

**方案三：外部短期 Token**

在 `secrets/lark.env` 中只保留对应官方环境变量（请勿和方案一混用）：

```dotenv
LARKSUITE_CLI_APP_ID=cli_...
LARKSUITE_CLI_BRAND=feishu
LARKSUITE_CLI_DEFAULT_AS=user
LARKSUITE_CLI_USER_ACCESS_TOKEN=真实用户访问令牌
```

机器人身份则使用 `DEFAULT_AS=bot` 和 `LARKSUITE_CLI_TENANT_ACCESS_TOKEN`。外部 Token 到期后必须由提供方更新，CLI 不自动刷新。修改此文件后必须用 `docker compose up -d --force-recreate` 重新创建容器，单纯 restart 不会重新加载 env_file。

`secrets/lark.env` 可选，缺失时不影响 Multica 与 Codex。文件已被 Git 和镜像构建忽略，但环境变量凭证可被具有 Docker 管理权限的人及容器内同用户进程读取。不要把凭证写到 Agent 指令或日志，也不要输出带已解析环境变量的 `docker compose config`（仅校验用 `docker compose config --quiet`）。

参考：[飞书 CLI 官方文档](https://www.feishu.cn/feishu-cli) · [开源仓库](https://github.com/larksuite/cli) · [飞书 CLI 能力与最佳实践](https://bytedance.larkoffice.com/wiki/ILuTww7Xcimb6GkhH0mcK2f4nS7)。

### GitLab CLI（glab）

镜像固定安装 `glab 1.130.0 (9b430a11f)`，从官方发行包下载并验证 SHA-256 和构建号。项目的 `glab-config.yml` 为默认配置模板：首次启动自动复制到持久化的 `~/.config/glab-cli/config.yml`，默认 GitLab 地址为 `git.patsnap.com`，启动时从 `GLAB_HOST` 同步默认服务器，不覆盖已有登录凭证。

```bash
docker compose exec daemon glab --version
docker compose exec daemon glab config get host --global
docker compose exec daemon glab auth login --hostname git.patsnap.com
docker compose exec daemon glab auth status --hostname git.patsnap.com
```

**使用 PAT 自动登录（适合容器）：**

在公司 GitLab 创建适合所需操作的 Personal Access Token，然后创建或编辑本地忽略的 `secrets/glab.env`：

```dotenv
GLAB_HOST=git.patsnap.com
GLAB_PAT=你的GitLab PAT
```

```bash
chmod 600 secrets/glab.env
docker compose up -d --build --force-recreate
docker compose exec daemon glab auth status --hostname git.patsnap.com
```

容器启动时自动通过 `glab auth login --stdin --insecure-storage` 将 PAT 写入持久化的 CLI 登录配置，无需依赖 Agent 的环境变量。修改 `GLAB_HOST`（仅主机名，可带端口，不含协议）或轮换 Token 后重新创建容器即可。`secrets/glab.env` 可选，未填写不影响 Multica；GitLab 网络或认证失败时启动日志会提示，但继续运行 Multica。不要在仓库配置模板中填写 Token，保护 Docker Volume 和本地凭证文件。该可选 env_file 的内容也可被拥有 Docker 管理权限的人查看。

Git SSH clone/push 仍需单独配置容器内 SSH 凭证或选用 HTTPS 认证。

### 持久化与隔离

- Docker named volume `runtime_home` 保存 `/home/node`，包括 `.multica`（独立的 container profile 与 daemon ID）、`.codex`、用户级 Skill、Git/SSH 配置、浏览器状态、缓存和 `multica_workspaces` 任务目录。
- npm 全局安装的额外用户工具默认写入 `~/.local`；Python 额外依赖使用项目 venv 或 pipx。需要系统级依赖时扩展 Dockerfile 后重建。
- 未挂载宿主机 Home、Docker socket 或 SSH 私钥；不使用 privileged。容器进程以普通用户运行，不会直接修改宿主机文件。Docker 容器不是绝对安全边界；同容器中的任务共享此用户数据，不适用于互不信任的任务。
- 如果要访问公司 GitLab、私有包源或内网，请在容器内单独配置对应认证、网络和 CA；默认不会继承 Mac 的登录状态或凭证。
- **不要执行 `docker compose down -v` 除非确认要清空数据**：它将删除登录态、工作区、daemon 标识和其他持久化文件。

## 本地验证记录

- arm64 镜像成功构建；普通用户身份、工具版本、持久化目录可写、Playwright Skill 安装均已验证。
- Chromium 无头浏览器打开容器内的测试网页并获取页面 snapshot 成功。
- 从容器访问 Multica SaaS 及自托管局域网实例的 `/health` 均返回 HTTP 200。
- 容器使用 Magpie 网关完成 Codex 真实推理，返回预期的测试响应。
- 使用自托管 Multica 实例启动 daemon，容器内状态查询返回 `running`；尚未独立验证 Multica 内完整 Agent 任务，x86_64 镜像未实测。

参考：[Multica 容器运行说明](https://multica.ai/docs/zh/daemon-runtimes) · [Multica CLI](https://multica.ai/docs/cli) · [Playwright CLI](https://github.com/microsoft/playwright-cli) · [Ego Lite](https://lite.ego.app/)
