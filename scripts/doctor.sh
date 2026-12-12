#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# Launch from the host; run checks inside the same container and identity as the Agent.
# Never print raw CLI output or credential values.
docker compose exec -T daemon python3 - <<'PY'
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tomllib
from urllib import error, parse, request

failures = 0

def report(name, state, detail):
    global failures
    failures += state == "FAIL"
    print(f"[{state:<4}] {name:<23} {detail}", flush=True)

def run(*argv, timeout=12):
    try:
        return subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True,
                              text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        return None

def data(result):
    if result is not None and result.returncode == 0:
        try:
            value = json.loads(result.stdout)
            return value if isinstance(value, dict) else {}
        except (ValueError, TypeError):
            pass
    return {}

def reason(result):
    if result is None:
        return "命令不可用或超时"
    text = (result.stdout + result.stderr).lower()
    if "host key verification failed" in text or "host key is known" in text:
        return "SSH 主机未受信任"
    if "permission denied (publickey)" in text:
        return "SSH 公钥未授权"
    if "eof" in text:
        return "连接 EOF"
    if "401" in text or "unauthorized" in text:
        return "认证失败"
    if "403" in text or "forbidden" in text:
        return "权限不足"
    if "connection refused" in text or "connection reset" in text:
        return "网络连接失败"
    return f"检查失败（退出码 {result.returncode}）"

secrets = {}
try:
    for line in Path("/run/secrets/runtime_credentials").read_text().splitlines():
        k, sep, v = line.partition("=")
        if sep and not k.startswith("#"):
            if k in secrets:
                raise ValueError("duplicate key")
            secrets[k] = v
except (OSError, ValueError):
    report("Runtime credentials", "FAIL", "凭证文件不可读或格式错误")
else:
    required = all(secrets.get(k) for k in ("MULTICA_PAT", "MODEL_API_KEY"))
    report("Runtime credentials", "OK" if required else "FAIL",
           "必需凭证已配置" if required else "缺少必需凭证")

r = run("multica", "--profile", "container", "daemon", "status", "--output", "json")
d = data(r)
if d.get("status") == "running":
    report("Multica daemon", "OK", f"Running; {d.get('running_task_count', 0)} running task(s), max {os.environ.get('MULTICA_DAEMON_MAX_CONCURRENT_TASKS', '2')}")
else:
    report("Multica daemon", "FAIL", reason(r))

try:
    config = tomllib.loads((Path.home() / ".codex/config.toml").read_text())
    model = os.environ["CODEX_MODEL"]
    provider = os.environ["CODEX_MODEL_PROVIDER"]
    url = os.environ["CODEX_BASE_URL"].rstrip("/")
    assert config["model"] == model and config["model_provider"] == provider
    assert config["model_providers"][provider]["base_url"].rstrip("/") == url
except (OSError, KeyError, ValueError, AssertionError):
    report("Codex config", "FAIL", "配置未同步或无效")
else:
    report("Codex config", "OK", f"{model}")

    class NoRedirect(request.HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            return None

    if not secrets.get("MODEL_API_KEY"):
        report("Codex model gateway", "FAIL", "缺少 API Key")
    else:
        try:
            req = request.Request(url + "/models", headers={
                "Authorization": "Bearer " + secrets["MODEL_API_KEY"]})
            with request.build_opener(NoRedirect).open(req, timeout=8) as res:
                models = json.load(res).get("data", [])
            if any(m.get("id") == model for m in models):
                report("Codex model gateway", "OK", "/models 可达且包含配置模型（未测试推理）")
            else:
                report("Codex model gateway", "FAIL", "/models 未返回配置模型")
        except error.HTTPError as e:
            report("Codex model gateway", "FAIL", f"/models HTTP {e.code}")
        except (OSError, ValueError, TypeError, AttributeError):
            report("Codex model gateway", "FAIL", "网关连接、TLS 或响应格式异常")

r = run("lark-cli", "whoami")
d = data(r)
configured = bool(os.environ.get("LARK_APP_ID") or any(
    secrets.get(k) for k in ("LARK_APP_SECRET", "LARK_USER_ACCESS_TOKEN", "LARK_TENANT_ACCESS_TOKEN")))
if not configured and not d.get("available") and not d.get("appId"):
    report("Feishu", "SKIP", "未配置认证")
elif os.environ.get("LARK_APP_ID") and d.get("appId") != os.environ["LARK_APP_ID"]:
    report("Feishu", "FAIL", "实际应用身份与配置不一致")
elif d.get("identity") in ("bot", "user"):
    identity = d["identity"]
    endpoint = "/open-apis/bot/v3/info" if identity == "bot" else "/open-apis/authen/v1/user_info"
    r = run("lark-cli", "api", "GET", endpoint, "--as", identity)
    if data(r).get("ok") is True:
        report("Feishu", "OK", f"{identity} 真实 API 请求成功")
    else:
        report("Feishu", "FAIL", f"{identity}: {reason(r)}")
else:
    report("Feishu", "FAIL", "无法识别有效身份")

host = os.environ.get("GLAB_HOST", "")
if not host:
    report("GitLab API", "SKIP", "未设置 GitLab 主机")
    report("GitLab SSH", "SKIP", "未设置 GitLab 主机")
else:
    r = run("glab", "config", "get", "token", "--host", host)
    if not secrets.get("GLAB_PAT") and not (r and r.returncode == 0 and r.stdout.strip()):
        report("GitLab API", "SKIP", "未配置 PAT")
    else:
        protocol = os.environ.get("GLAB_API_PROTOCOL") or "http"
        r = run("glab", "config", "get", "api_protocol", "--host", host)
        if protocol not in ("http", "https"):
            report("GitLab API", "FAIL", "GLAB_API_PROTOCOL 必须为 http 或 https")
        elif r is None or r.returncode != 0 or r.stdout.strip() != protocol:
            report("GitLab API", "FAIL", f"API 协议未同步，预期 {protocol}；请更新启动配置")
        else:
            r = run("glab", "api", "user", "--hostname", host)
            d = data(r)
            if d.get("id") and d.get("username"):
                report("GitLab API", "OK", f"{protocol}://{host}/api/v4/ 已验证用户身份")
            else:
                report("GitLab API", "FAIL", f"{protocol}://{host}/api/v4/: {reason(r)}")
    try:
        hostname = parse.urlsplit("//" + host).hostname
    except ValueError:
        hostname = None
    if hostname:
        r = run("ssh", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5",
                "-o", "StrictHostKeyChecking=yes", "git@" + hostname)
        if r is not None and (r.returncode == 0 or "Welcome to GitLab" in r.stdout + r.stderr):
            report("GitLab SSH", "OK", "SSH 登录成功")
        else:
            report("GitLab SSH", "FAIL", reason(r))
    else:
        report("GitLab SSH", "FAIL", "主机名无效")

def check_guancli():
    name = "GuanCLI PAT"
    profile = "multica-runtime"
    result = run("guancli", "auth", "status", "--profile", profile)
    if result is None or result.returncode != 0:
        if result is not None and f"未找到配置 '{profile}'" in (result.stdout + result.stderr):
            if secrets.get("GUANCLI_PAT"):
                report(name, "FAIL", "已配置 GUANCLI_PAT，但容器中没有登录配置")
            else:
                report(name, "SKIP", "未配置 PAT 或手动登录")
        else:
            report(name, "FAIL", reason(result))
        return

    fields = {}
    for line in result.stdout.splitlines():
        key, sep, value = line.partition(":")
        if sep:
            fields[key.strip()] = value.strip()

    expected_url = os.environ.get("GUANCLI_BI_URL", "").rstrip("/")
    if expected_url and fields.get("URL", "").rstrip("/") != expected_url:
        report(name, "FAIL", "登录配置的 BI 地址与 GUANCLI_BI_URL 不一致")
        return
    if fields.get("登录方式") != "personal_token":
        report(name, "FAIL", "当前配置未使用 PAT 登录")
        return
    status = fields.get("PAT")
    # auth status also exits successfully when the server rejects the PAT.
    if status != "有效":
        detail = f"PAT {status}" if status in ("无效", "已过期", "无法验证") else "无法识别 PAT 状态"
        report(name, "FAIL", detail)
        return

    identity = run("guancli", "auth", "whoami", "--profile", profile)
    if identity is not None and identity.returncode == 0:
        report(name, "OK", "PAT 有效，已验证登录身份")
    else:
        report(name, "FAIL", f"PAT 有效，身份验证失败（{reason(identity)}）")

check_guancli()

# Launch the preinstalled Chromium directly, without creating a persistent browser session.
browser = r"""
const { chromium } = require(require.resolve('playwright', {
  paths: ['/usr/local/lib/node_modules/@playwright/cli']
}));
(async () => {
  const browser = await chromium.launch({headless: true, timeout: 10000});
  try {
    const page = await browser.newPage();
    await page.setContent('<title>doctor</title>');
    if (await page.title() !== 'doctor') throw Error('browser check failed');
  } finally { await browser.close(); }
})().catch(() => process.exit(1));
"""
r = run("node", "-e", browser, timeout=20)
report("Playwright Chromium", "OK" if r and r.returncode == 0 else "FAIL",
       "无头浏览器启动成功" if r and r.returncode == 0 else reason(r))

if not os.environ.get("DOCKER_HOST"):
    report("Docker (DooD)", "SKIP", "未开启 DooD")
else:
    engine = run("docker", "version", "--format", "{{.Server.Version}}")
    compose = run("docker", "compose", "version", "--short")
    buildx = run("docker", "buildx", "version")
    if all(r and r.returncode == 0 for r in (engine, compose, buildx)):
        report("Docker (DooD)", "OK", "引擎可达，Compose 和 Buildx 可用")
    else:
        report("Docker (DooD)", "FAIL", "检查 Docker socket、群组权限或 CLI 插件")
    root = Path(os.environ.get("MULTICA_WORKSPACES_ROOT", ""))
    ready = root.is_absolute() and root.is_dir() and os.access(root, os.W_OK)
    report("Docker workspace", "OK" if ready else "FAIL",
           "共享工作目录可写" if ready else "共享工作目录未配置或不可写")

disk = shutil.disk_usage(Path.home())
used = round(disk.used / disk.total * 100)
report("Disk usage", "FAIL" if used >= 95 else "OK",
       f"{used}% used; {disk.free / 1024**3:.1f} GiB free")
print(f"\nDoctor: {failures} failed check(s).", flush=True)
sys.exit(1 if failures else 0)
PY
