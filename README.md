# Multica Daemon Runtime (Docker)

在独立 Linux 容器中运行 Multica 守护进程和 Codex。支持 Apple Silicon（arm64）和 x86_64；宿主机只需 Docker + Docker Compose v2。

## 项目目录与执行位置

```text
.
├── Dockerfile                     # 镜像构建入口：安装工具、固定版本、复制运行脚本
├── docker-compose.yml             # 宿主机部署入口
├── docker-compose.dood.yml         # 可选 DooD 配置
├── docker/
│   └── runtime/                   # 构建时复制进镜像，容器运行时使用
│       ├── start-multica.sh        # 初始化配置、认证并启动 daemon
│       ├── runtime-secrets.sh      # 供运行脚本 source 的凭证读取函数
│       └── lark-cli-wrapper.sh     # 调用飞书 CLI 时按需注入 Token
├── scripts/                       # 维护者在宿主机执行
│   ├── doctor.sh                  # 通过 Compose 在运行中的容器内检查环境
│   └── update-versions.py          # 查询官方版本并更新根目录 Dockerfile
├── tests/                         # 维护者从宿主机启动的隔离测试
│   ├── smoke-startup.sh            # 模拟凭证、离线验证启动逻辑
│   └── smoke-dood.sh               # 验证 Docker 构建、Compose 和共享目录
├── .env.example                   # 普通配置模板
├── runtime.env.example            # 凭证模板
├── .env                           # 本地普通配置，Git 忽略
├── secrets/runtime.env            # 本地凭证，Git 忽略
└── workspaces/                    # 可选业务工作区，Git 忽略
```

| 执行阶段 | 文件 | 如何执行 |
| --- | --- | --- |
| 镜像构建 | `Dockerfile` 的 `RUN` 步骤 | 在宿主机运行 `docker compose build` 或 `docker compose up -d --build`，由 Docker 在构建环境中安装工具 |
| 容器启动 | `docker/runtime/start-multica.sh` | 镜像内路径为 `/usr/local/bin/start-multica`，由镜像 CMD 或 Compose 自动调用 |
| 容器内工具调用 | `docker/runtime/lark-cli-wrapper.sh`、`runtime-secrets.sh` | 包装器安装到 `/opt/runtime/bin/lark-cli`；凭证函数安装到 `/usr/local/lib/runtime-secrets.sh` 并由启动脚本和包装器加载 |
| 宿主机维护 | `scripts/doctor.sh`、`scripts/update-versions.py` | 维护者手动执行；Doctor 将检查代码发送到容器执行，版本更新脚本直接修改本地 Dockerfile |
| 维护者验证 | `tests/smoke-*.sh` | 在宿主机执行，在隔离测试容器中验证 |

软件安装步骤集中在 Dockerfile，目前无需单独的构建脚本目录。`.dockerignore` 仅允许 Dockerfile 和 `docker/runtime/*.sh` 进入构建上下文，维护脚本、测试、本地配置、凭证和业务工作区均不传入构建。

## 预装环境

| 工具 | 用途 |
| --- | --- |
| Multica CLI | 注册并运行 Codex runtime，版本见 Dockerfile |
| Codex CLI | Agent 任务，版本见 Dockerfile |
| Node.js 22、npm、pnpm、yarn | Node / 前端开发 |
| Python 3、pip、venv、pipx | Python 开发 |
| Git、SSH、curl、jq、ripgrep、build-essential 等 | 常用研发工具 |
| Chromium、Playwright CLI、Agent Skill | 网页操作与测试，CLI 版本见 Dockerfile |
| 飞书 CLI 1.0.100、官方 Agent Skills | 飞书操作（需单独授权） |
| GitLab CLI 1.130.0 | GitLab 项目、Issue、MR |
| GuanCLI 1.0.79、官方 Agent Skill | 观远 BI 查询（支持 PAT） |
| Docker CLI 29.8.2、Compose、Buildx | 可选 DooD 业务容器开发与测试 |

[Ego Lite 官方仓库](https://github.com/citrolabs/ego-lite) 尚未提供 Linux 版，因此使用容器内的 Playwright Chromium 作为浏览器自动化替代方案，不继承 Mac 的浏览器登录态。

## 构建缓存

Dockerfile 按“系统依赖 → Python / Docker / pnpm → GitLab / 飞书 / GuanCLI → Playwright 与 Chromium → Multica → Codex → 用户环境与 Skill → 运行脚本”的顺序组织。稳定、下载量大的依赖在前，常更新的工具和项目脚本在后。各工具的版本 ARG 紧邻安装步骤声明，避免版本变更让更早的 RUN 失去缓存。

| 修改内容 | 可复用的前置缓存 | 需要重新执行的主要步骤 |
| --- | --- | --- |
| `docker/runtime/*.sh` | 全部工具安装、用户环境和 Skill | 对应文件及后续的 COPY |
| `CODEX_VERSION` | 系统依赖、其他 CLI、Chromium | Codex 安装及后续步骤 |
| `MULTICA_VERSION` | 系统依赖、其他集成、Playwright / Chromium | Multica、Codex 安装及后续步骤 |
| `PLAYWRIGHT_CLI_VERSION` | 系统依赖、Python / Docker / pnpm、GitLab / 飞书 / GuanCLI | Playwright / Chromium、Multica、Codex 及后续步骤 |

npm 安装使用 BuildKit 的 `/root/.npm` 缓存挂载；即使某层需要重新执行，也能复用之前下载的包。下载缓存保留在构建器中，不写入最终镜像。APT 仍在同一 RUN 中执行 update、install 和索引清理。

查看每一步是否命中 `CACHED`：

```bash
docker compose --progress plain build daemon
```

首次使用调整后的 Dockerfile 会重建受影响的层，此后相同构建器可以复用缓存。更换构建器、清理缓存、更新基础镜像或修改前置安装步骤，仍会影响后续层；层缓存也不会替代构建前的基础镜像元数据检查。

依据：[Docker 缓存优化](https://docs.docker.com/build/cache/optimize/) · [ARG 对缓存的影响](https://docs.docker.com/reference/dockerfile/#impact-on-build-caching) · [Dockerfile 构建最佳实践](https://docs.docker.com/build/building/best-practices/)。

## 统一配置

日常只维护两个文件：

| 文件 | 内容 |
| --- | --- |
| `.env` | 服务地址、模型、飞书 App ID、GitLab 主机等非敏感运行时配置 |
| `secrets/runtime.env` | PAT、模型 API Key、飞书 App Secret 等凭证 |

首次部署（已有配置的实例不需要重复复制）：

```bash
cp .env.example .env
mkdir -p secrets
chmod 700 secrets
cp runtime.env.example secrets/runtime.env
chmod 644 secrets/runtime.env
```

Docker Compose 将私有目录下的凭证文件作为只读 Secret 挂载到容器，文件需允许容器内普通用户读取。两份实际配置均被 Git 和镜像构建忽略。凭证文件使用字面量 `KEY=VALUE` 格式，无需引号，不执行 Shell 表达式；不要把凭证写入日志。

### .env：普通配置

- **Multica**：默认连接 SaaS（`https://api.multica.ai`），自托管实例设置 `MULTICA_SERVER_URL` 和可选 `MULTICA_WORKSPACE`。通过 `MULTICA_DAEMON_MAX_CONCURRENT_TASKS` 配置最大并发任务数（默认 2，必须为正整数）。宿主 Mac 上的服务使用容器可达地址，如 `http://host.docker.internal:8080`，而不是容器内的 localhost。
- **Codex**：`CODEX_MODEL`、`CODEX_MODEL_PROVIDER`、`CODEX_PROVIDER_NAME`、`CODEX_BASE_URL`。默认接宿主机 Magpie 网关，使用 OpenAI Responses API。Multica Agent 的 Model 选项留空即可使用这里的默认模型。
- **飞书**：`LARK_APP_ID`、`LARK_APP_BRAND`、`LARK_DEFAULT_AS`。
- **GitLab**：`GLAB_HOST` 默认 `git.patsnap.com`，仅填写主机名（可含端口），不含协议；`GLAB_API_PROTOCOL` 默认 `http`，与公司 GitLab 一致。其他实例可设置为 `https`。
- **观远 BI**：`GUANCLI_BI_URL` 默认 `https://zhihuiya.guandatacloud.com`，需要使用其他环境时填写其 HTTPS 地址。
- **工具版本**由 Dockerfile 的构建参数固定管理，不属于运行时配置。维护者升级时修改 Dockerfile 并重建镜像；GLAB 仍校验官方发行包的 SHA-256 和指定版本。

### secrets/runtime.env：敏感凭证

```dotenv
MULTICA_PAT=
MODEL_API_KEY=
LARK_APP_SECRET=
GLAB_PAT=
GUANCLI_PAT=
LARK_USER_ACCESS_TOKEN=
LARK_TENANT_ACCESS_TOKEN=
```

- `MULTICA_PAT`：必填，从实际连接的 Multica 实例 Settings → API Tokens 获取。
- `MODEL_API_KEY`：必填，模型网关的 API Key。
- `LARK_APP_SECRET`：可选，飞书应用密钥（不是 Access Token），配合 `.env` 的 App ID 自动配置机器人身份。
- `GLAB_PAT`：可选，GitLab Personal Access Token。
- `GUANCLI_PAT`：可选，观远 BI 的个人访问令牌，以 `gdpat_` 开头。
- 飞书短期 Token 作为 App Secret 的替代方案：只填写 `LARK_USER_ACCESS_TOKEN`（user）或 `LARK_TENANT_ACCESS_TOKEN`（bot）之一，并在 `.env` 中选择匹配的 `LARK_DEFAULT_AS`。CLI 会在调用时读取真实 Token，不自动刷新外部短期 Token。

## 一键启动

首次部署、修改 Dockerfile 或 `docker/runtime/` 下的脚本时需要构建镜像：

```bash
docker compose up -d --build
```

日常修改 `.env` 或 `secrets/runtime.env` 属于运行时配置，直接复用本地镜像，不触发 Docker Hub 元数据解析：

```bash
docker compose up -d --no-build --pull never --force-recreate
```

`--build` 即使命中缓存也可能访问镜像仓库（如 `load metadata for docker.io/library/node:22-bookworm-slim`）；只在确实修改了构建内容时使用。

启动脚本根据统一配置自动生成或更新工具原生配置，包括 Codex 的 `~/.codex/config.toml`（保留其他原生设置）、GLAB 的 `~/.config/glab-cli/config.yml`、飞书应用 profile 和 Multica 登录状态。无需单独维护这些工具配置文件；模型、默认主机等受管字段以 `.env` 为准。

```bash
docker compose logs -f daemon
docker compose exec daemon multica --profile container daemon status
docker compose exec daemon multica --profile container runtime list
```

在 Multica 的 Runtimes 页面选择 **Multica Docker** 设备上的 Codex runtime。此配置不会停止 Mac 上已有的 daemon。

容器运行状态以 Docker Healthcheck 为准，`docker compose ps` 显示 `healthy` 表示 Multica daemon 已就绪；第三方服务网络不作为容器健康的门禁。GLAB 或飞书初始化失败只记录告警，核心 Multica/Codex 必需配置或认证失败仍会阻止启动并由 Docker 重试。

## 日常操作

```bash
docker compose exec daemon bash    # 容器命令行
docker compose restart daemon     # 普通重启
docker compose down               # 停止（保留 Volume）
docker compose up -d --no-build   # 再启动（复用本地镜像）
```

### 一键更新工具版本

宿主机安装 Python 3.9 或更高版本后，在项目目录运行：

```bash
./scripts/update-versions.py
```

脚本从 Multica 官方 GitHub 最新稳定 Release 和 npm 上 `@openai/codex`、`@playwright/cli` 的 `latest` 标签查询版本，只更新 Dockerfile 中对应的三个 ARG。所有查询和参数检查通过后才写入，任一失败时返回非零退出码并保留原文件。默认定位项目根目录下的 Dockerfile，也可以通过 `--dockerfile /path/to/Dockerfile` 指定；从其他目录使用脚本的绝对路径调用时也能正确定位。

仅查看更新内容：

```bash
./scripts/update-versions.py --dry-run
```

更新后，在没有正在执行的任务时重建并启用新版本：

```bash
docker compose up -d --build
```

### 一键诊断

```bash
./scripts/doctor.sh
```

在容器内检查必需凭证、守护进程、Codex 原生配置和模型网关（`/models`，不消耗推理额度）、飞书真实 API、GitLab API 协议与真实请求、SSH、Chromium 启动和磁盘空间。不输出密钥或原始认证响应。不改变账户、任务或远端资源；没有配置的可选 API 显示 SKIP。任何失败检查会返回非零退出码，方便后续自动化检查。注意 Docker Healthcheck 只检查 daemon 就绪，Doctor 是更全面的工具诊断。

### Docker 容器开发（可选 DooD）

默认不挂载 Docker socket。启用后，Runtime 中的非 root Agent 通过 Docker CLI 调用宿主的 Docker Engine，业务容器与 Runtime 平级，无需 DinD 或 privileged 模式。支持 Linux Docker Engine 和 Mac OrbStack。

1. 在项目目录创建专用共享工作区：`mkdir -p workspaces`。Linux 上确保该目录对容器用户 UID/GID 1000 可写（如由管理员将该专用目录的所有者设为 `1000:1000`）。
2. 确认宿主 Docker socket 的路径和容器内对应的 GID。在标准 Linux Docker Engine 上通常为 `/var/run/docker.sock`，GID 可通过 `stat -c %g /var/run/docker.sock` 查询。Mac OrbStack 默认 socket 挂载到 Linux 容器后实测 GID 为 `0`；不要修改 socket 为全员可写。
3. 在已有 `.env` 中添加以下配置，工作区填写实际绝对路径：

   ```dotenv
   COMPOSE_FILE=docker-compose.yml:docker-compose.dood.yml
   DOOD_SOCKET_PATH=/var/run/docker.sock
   DOOD_SOCKET_GID=0
   DOOD_WORKSPACES_ROOT=/absolute/path/to/multical-daemon-runtime/workspaces
   ```

4. 确认没有正在执行的 Multica 任务后，执行 `docker compose up -d --build`。以后仍可使用 `docker compose` 和 `./scripts/doctor.sh` 命令；Doctor 将额外检查 Docker 引擎、Compose、Buildx 和共享目录权限。

   ```bash
   docker compose exec daemon docker version
   docker compose exec daemon docker compose version
   docker compose exec daemon docker buildx version
   ./tests/smoke-dood.sh
   ```

Agent 在共享工作区可直接运行 `docker build`、`docker compose up -d` 和 `docker compose logs`。源码目录在宿主和 Runtime 中使用同一个绝对路径，因此业务 Compose 的 `./src:/app/src` 等相对 bind mount 能正确解析。业务端口发布到宿主；在 Runtime 中使用 `host.docker.internal`（OrbStack）或 Linux 宿主可达地址，而不是 Runtime 的 `localhost`。

**已有实例切换注意事项**：原 `/home/node` Volume 和旧 `/home/node/multica_workspaces` 完整保留，不自动搬迁 Git worktree 或已有任务。DooD 模式下 daemon 使用新共享工作区；已有任务如仍指向旧路径，不应直接用该路径执行需要 bind mount 的 Compose，建议在新工作区新建任务。关闭时移除 `.env` 中的 `COMPOSE_FILE` 配置，再运行 `docker compose up -d --no-build --force-recreate`，恢复原工作区。不要删除任何 Volume。

**安全边界**：能访问 Docker socket 的 Agent 实际上能够管理宿主 Docker 引擎中的全部容器及其可访问数据。仅在信任的专用研发主机或独立 Linux VM 上开启；不要与生产或其他不受信任的任务共用引擎。任务结束后应清理自己创建的 Compose 项目，不要执行全局 prune 或删除其他服务。

### 浏览器自动化

`docker compose up -d` 会随 daemon 启动 Playwright Dashboard。在 Docker 宿主机打开 [Playwright Dashboard](http://127.0.0.1:8939/)，有会话启动时会自动出现在列表里。选中标签页即可观看，点击 **Enable interactive mode** 可接管登录，按 `Esc` 退出交互模式。

Dashboard 的端口映射绑定在宿主机的 `127.0.0.1`。如需更换端口，在 `.env` 设置 `PLAYWRIGHT_DASHBOARD_PORT` 后运行 `docker compose up -d`。首次应用配置或更换端口会重建 daemon 容器，结束容器中正在运行的浏览器会话。

Playwright 在容器中默认以无头模式运行，已为 Codex 安装全局 Skill：

```bash
docker compose exec daemon playwright-cli -s=demo open https://example.com --browser=chromium
docker compose exec daemon playwright-cli -s=demo snapshot
docker compose exec daemon playwright-cli -s=demo close
```

Dockerfile 通过 Playwright 原生变量 `PLAYWRIGHT_MCP_USER_DATA_DIR` 将镜像的默认 profile 固定为 `/home/node/.browser-profiles/default`。普通的 `playwright-cli open` 会复用该目录，直接打开网址或先开空白页再 `goto` 都能保存登录态。容器重建时请保留 `runtime_home` 卷。网站登录过期后可在 Dashboard 重新登录。

同一 profile 同时供一个浏览器实例使用。任务结束后用同一会话名执行 `playwright-cli close`，下个任务可重新打开。并发任务或使用不同浏览器时可传各自的 `--profile`。需要临时会话时，用 `env -u PLAYWRIGHT_MCP_USER_DATA_DIR playwright-cli open`。

### 飞书 CLI（可选）

推荐在 `.env` 配置 App ID 和 `LARK_DEFAULT_AS=bot`，在 `secrets/runtime.env` 配置 App Secret。启动时使用 native config init 维护专属 `multica-runtime` profile，CLI 自动获取并更新 tenant access token。应用需拥有相应权限和目标资源访问权。

```bash
docker compose exec daemon lark-cli whoami
```

要访问个人资源，可在已配置应用的基础上一次性 OAuth 用户授权：

```bash
docker compose exec daemon lark-cli auth login --domain docs,drive,im
docker compose exec daemon lark-cli auth status --verify
```

也可不填写飞书 App ID 和 App Secret，手动运行 `lark-cli config init` 后授权。选择实际所需权限域，个人身份调用使用 `--as user`。OAuth 登录态在 Volume 中持久化；应用允许 refresh token 时可自动续期。

短期 Token 模式与 App Secret 模式不得混用。短期 Token 仅在 lark-cli 调用时注入，避免依赖 Agent shell 继承敏感环境变量。

参考：[飞书 CLI](https://www.feishu.cn/feishu-cli) · [官方开源仓库](https://github.com/larksuite/cli)。

### GitLab CLI

在 `.env` 配置 `GLAB_HOST=git.patsnap.com` 和 `GLAB_API_PROTOCOL=http`，在 `secrets/runtime.env` 配置 `GLAB_PAT`。启动时先同步该主机的 API 协议（修正持久卷中旧的 HTTPS 配置），再用标准输入重新配置 CLI 认证，不覆盖其他主机已保存的凭证。未配置 PAT 时仍会同步协议，保留手动登录的凭证；登录初始化失败不阻止 Multica 启动。

```bash
docker compose exec daemon glab --version
docker compose exec daemon glab config get host --global
docker compose exec daemon glab config get api_protocol --host git.patsnap.com
docker compose exec daemon glab auth status --hostname git.patsnap.com
docker compose exec daemon glab api user --hostname git.patsnap.com
```

PAT 已写入本地配置不等于真实 API 可达，需通过 API 请求验证。公司实例的 REST API 应为 `http://git.patsnap.com/api/v4/`，GraphQL 应为 `http://git.patsnap.com/api/graphql/`。API 的 HTTP/HTTPS 协议与 Git 的 SSH 协议独立；Git SSH clone/push 需要容器自己的 SSH 密钥和可信 `known_hosts`（公钥必须在 GitLab 授权），不要复制或共享 Mac 的私钥。

### 观远 GuanCLI（可选）

在 [公司 BI 个人访问令牌页面](https://zhihuiya.guandatacloud.com/personal-access-token) 创建 PAT，填入 `secrets/runtime.env` 的 `GUANCLI_PAT`。容器启动时会验证令牌，验证通过后保存并启用 `multica-runtime` 配置。GuanCLI 将配置保存在 `runtime_home` Volume 中，Codex 可直接调用。令牌无效或网络不可达时会记录告警并继续启动。更新令牌后，按上面的运行时配置命令重新创建容器即可。

也可以在容器内交互登录。运行以下第一条命令后选择「直接输入 Personal Access Token」并粘贴令牌，随后检查认证状态和身份。

```bash
docker compose exec daemon guancli auth login --profile multica-runtime --url https://zhihuiya.guandatacloud.com
docker compose exec daemon guancli auth status --profile multica-runtime
docker compose exec daemon guancli auth whoami --profile multica-runtime
```

首次使用时，`auth status` 应显示 `PAT: 有效`。有数据集读取权限时，可用 `docker compose exec daemon guancli ds tree` 确认访问权限。[GuanCLI 官方指南](https://docs.guandata.com/product/bi/guancli)

### 持久化与安全

- Named volume `runtime_home` 保存 `/home/node`：Multica profile 与 daemon ID、Codex、飞书、GLAB 认证、SSH 配置、用户级 Skills、浏览器状态和任务工作目录。
- npm 额外全局工具默认写入 `~/.local`；Python 项目依赖使用 venv 或 pipx。
- 默认不挂载 Mac Home、Docker socket 或 SSH 私钥，不以 privileged/root 运行。可选 DooD 模式会挂载 Docker socket 和专用共享工作区，失去对宿主 Docker 引擎的隔离。容器内同用户的任务仍可读取其持久化凭证，不适用于互不信任的任务。
- 普通配置才进入 Compose 环境变量。统一凭证文件只读挂载、使用 CLI 标准输入保存认证；外部飞书 Token 模式例外，仅在 CLI 调用时注入。
- 公司 GitLab、私有包源或内网需正常网络、认证和 CA，不会自动继承宿主机登录态。
- 不要执行 `docker compose down -v`，除非确认要清除全部登录、SSH 和任务数据。

## 验证范围

修改启动脚本后可运行离线 smoke test（使用已构建镜像、模拟凭证和隔离容器，不访问真实服务）：

```bash
./tests/smoke-startup.sh
```


arm64 镜像、Multica daemon、Codex 模型网关、Playwright Chromium 和飞书机器人认证此前均已实际验证。GitLab HTTP API 取决于公司网络和 PAT，SSH 取决于公钥授权；x86_64 镜像尚未实测。

参考：[Multica 容器运行说明](https://multica.ai/docs/zh/daemon-runtimes) · [Docker Compose Secrets](https://docs.docker.com/compose/how-tos/use-secrets/) · [Playwright CLI](https://github.com/microsoft/playwright-cli)。
