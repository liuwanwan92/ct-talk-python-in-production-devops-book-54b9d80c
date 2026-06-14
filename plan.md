# 计划：为 ch11 部署示例添加可复现验收测试

## Context

用户在反复演练《Talk Python in Production》的部署示例时，最痛苦的问题是：**清掉一半环境后重跑部署脚本，脚本表面 exit 0 成功，容器也在跑，但 NGINX→App 代理链路偶尔是断的**。需要翻多层日志才能定位。

根本原因分析（已确认）：
1. **脚本 `set -eu pipefail` 有 bug**（缺少 `-o`，pipefail 实际未启用），管道错误被静默吞掉
2. **App 健康检查被注释掉**（core-app/compose.yaml 第 17-22 行），Docker 无法检测应用是否真的在响应
3. **NGINX 健康检查太浅**（只查 `service nginx status`，不测后端可达性），NGINX "healthy" 但 502
4. **build_containers.sh 中 app 和 NGINX 启动无等待/无就绪检查**，Granian 还没绑好端口 NGINX 就开始代理
5. **两个独立 compose 项目、两个独立 systemd service**，无启动顺序依赖
6. **静态 IP `174.44.0.100` + 硬编码 `proxy_pass`**，容器重建期间 IP 短暂不可达即 502

目标：创建验收测试入口和复跑压测脚本，在不修改现有部署脚本的前提下，稳定揪出"假成功"，并提供足够的分层诊断信息。

---

## 文件清单

### 新建文件（6 个）

| 文件 | 用途 |
|------|------|
| `book/ch11-example-setup/tests/lib_test_helpers.sh` | 共享测试工具库（输出、Docker 检查、HTTP 探测、等待、诊断） |
| `book/ch11-example-setup/tests/verify_deployment.sh` | 主验收测试脚本（分层检查：网络→容器→服务→端口→代理链→配置审计） |
| `book/ch11-example-setup/tests/verify_rerun.sh` | 复跑压测脚本（模拟部分清理、容器杀重启、网络重建等多场景） |
| `book/ch08-docker-performance-tips/faster-docker-example/tests/verify_deployment.sh` | ch08 简单版验收测试（自包含，不依赖 ch11 库） |
| `book/ch08-docker-performance-tips/faster-docker-example/tests/verify_rerun.sh` | ch08 复跑压测（更简单：compose down/up 循环） |

### 修改文件（3 个）

| 文件 | 修改内容 |
|------|----------|
| `book/ch11-example-setup/README.md` | 补充验收测试使用说明、场景说明、输出示例 |
| `book/ch08-docker-performance-tips/faster-docker-example/readme.md` | 补充测试段落 |
| `WARP.md` | 在 Testing & Linting Guidelines 中补充验收测试相关内容 |

---

## 详细设计

### 1. `lib_test_helpers.sh` — 共享测试工具库

提供以下功能组，供两个测试脚本 source 使用：

**输出层**
- `test_pass "message"` / `test_fail "message"` / `test_warn "message"` / `test_skip "message"`
- 带颜色的 `[PASS]` / `[FAIL]` / `[WARN]` / `[SKIP]` 前缀
- 内部维护 PASS/FAIL/WARN 计数器
- `test_summary` 打印汇总，`test_exit` 根据 FAIL 数返回 exit code 0 或 1

**Docker 检查层**
- `container_is_running <name>` — `docker inspect` 检查 status=running
- `container_ip <name> <network>` — 获取容器在指定网络上的 IP
- `container_network_attached <name> <network>` — 容器是否连上了指定网络
- `container_health <name>` — 返回 healthy/unhealthy/none
- `container_has_process <name> <pattern>` — `docker exec pgrep` 查进程
- `container_port_listening <name> <port>` — `docker exec` 内部查端口绑定

**网络检查层**
- `network_exists <name>` — `docker network inspect`
- `network_subnet <name>` — 获取子网配置
- `network_container_count <name>` — 连上的容器数

**HTTP 探测层**
- `http_status <url> [host_header]` — 返回 HTTP 状态码（curl -s -o /dev/null -w '%{http_code}'）
- `http_probe <url> [host_header]` — 返回状态码 + 前 500 字符 body（用于诊断）
- `container_http_status <container> <internal_url>` — 从容器内部发 curl

**连通性层**
- `tcp_reachable <host> <port> [timeout]` — 用 `/dev/tcp` 或 `nc` 测试 TCP 可达
- `container_reachable <from_container> <to_ip> <to_port>` — 容器间可达性

**等待层**（带超时的轮询）
- `wait_container_running <name> <timeout_sec>` — 等容器进入 running 状态
- `wait_http_healthy <url> <timeout_sec> [expected_code]` — 等 HTTP 返回预期状态码
- `wait_container_reachable <from> <to_ip> <to_port> <timeout_sec>` — 等容器间可达

**诊断层**
- `dump_container_state <name>` — 输出容器的 status、IP、网络、health、日志最后 20 行
- `dump_network_state <name>` — 输出网络详情和连接的容器列表
- `dump_proxy_chain` — 完整打印 NGINX 配置 + app IP + 连通性结果

**已知问题检测层**
- `check_script_pipefail_bug <script_path>` — 检测 `set -eu pipefail`（缺 `-o`）bug
- `check_compose_healthcheck <compose_path>` — 检查 compose 文件中是否有被注释掉的健康检查
- `check_systemd_ordering <service_name>` — 检查 systemd unit 是否有 After= 依赖

### 2. `verify_deployment.sh` — 主验收测试（ch11）

6 层检查，每层独立报告，最终汇总：

```
Layer 0 — 前置条件
  ├─ docker 命令可用
  ├─ docker compose 可用
  ├─ curl 可用
  └─ REPO_PATH 可推导（从脚本位置回溯 3 级）

Layer 1 — Docker 网络
  ├─ cluster-network 存在
  ├─ cluster-network 子网为 174.44.0.0/16
  └─ [WARN] 网络上连接的容器数量

Layer 2 — 容器状态
  ├─ video-collector 容器存在且 status=running
  ├─ video-collector 在 cluster-network 上
  ├─ video-collector IP == 174.44.0.100（与 nginx proxy_pass 一致）
  ├─ nginx 容器存在且 status=running
  ├─ nginx 在 cluster-network 上
  └─ certbot 容器存在（不要求 running，可一次性使用）

Layer 3 — 服务健康（容器内部）
  ├─ video-collector 内 granian 进程存在
  ├─ video-collector 内端口 15000 在监听
  ├─ nginx 内 nginx 进程存在
  ├─ nginx 内端口 80 在监听
  └─ [WARN] 健康检查配置审计（注释掉的/过浅的）

Layer 4 — 宿主机端口映射
  ├─ localhost:15000 可连接（app 直连）
  ├─ localhost:80 可连接（NGINX）
  ├─ curl localhost:15000 返回 HTTP 200
  └─ [INFO] 各端口响应时间

Layer 5 — 代理链端到端（核心检查）
  ├─ 通过 NGINX (port 80, Host: video-collector-test.com) 请求 /
  │   ├─ 期望 HTTP 200
  │   ├─ 如果 502 → FAIL + "NGINX 无法到达后端，检查 cluster-network 和 app IP"
  │   ├─ 如果 504 → FAIL + "后端 IP 可达但应用未响应，检查 granian 进程"
  │   └─ 如果 503 → FAIL + "后端过载"
  ├─ 通过 NGINX 请求 /static/ 下的已知文件（如果有）
  │   └─ 期望 HTTP 200 或 404（不是 502）
  └─ 从 nginx 容器内部 curl 174.44.0.100:15000
      └─ 期望 HTTP 200（验证容器间直连）

Layer 6 — 配置审计（WARN 级别，不导致 FAIL）
  ├─ 检查 deploy.sh / build_containers.sh / update-source.sh 的 pipefail bug
  │   └─ 如果存在 `set -eu pipefail`（缺 -o）→ WARN + 解释
  ├─ 检查 core-app/compose.yaml 健康检查是否被注释
  │   └─ 如果被注释 → WARN + 建议
  ├─ 检查 web-servers/compose.yaml 健康检查是否仅查进程不查后端
  │   └─ → WARN + 建议
  └─ 检查 systemd 服务（如果存在）是否有 After= 依赖
      └─ 如果 core-app 和 web-servers 无顺序依赖 → WARN
```

**命令行参数：**
- `--diagnose`：每层都输出完整诊断信息（默认只输出 FAIL/WARN 详情）
- `--quiet`：只输出 FAIL 行和最终汇总（适合 CI）
- `--layer N`：只运行指定层
- `--timeout N`：等待超时秒数（默认 30）

**Exit code：** 0 = 全部 PASS（可能有 WARN），1 = 至少一个 FAIL，2 = 前置条件不满足

### 3. `verify_rerun.sh` — 复跑压测脚本（ch11）

核心设计：**每个场景 = 干扰操作 + 重新部署 + 验收测试**，验证最终状态与预期一致。

```
场景 1 — 基线检查
  操作：无（直接运行 verify_deployment.sh）
  目的：确认当前状态健康，作为后续场景的基准

场景 2 — 幂等性重跑
  操作：连续执行 build_containers.sh 两次
  目的：验证不改变任何状态的二次部署不会破坏链路
  假成功检测：第二次 deploy 的 exit 0 后链路是否仍然通

场景 3 — 杀掉 app 容器后自动恢复
  操作：docker kill video-collector
  等待：restart: unless-stopped 触发自动重启（等 60 秒）
  验证：verify_deployment.sh
  假成功检测：Docker 报告 running 但 Granian 还没绑好端口

场景 4 — 杀掉 nginx 容器后自动恢复
  操作：docker kill nginx
  等待：自动重启（等 30 秒）
  验证：verify_deployment.sh

场景 5 — 部分清理：仅 compose down core-app 再重部署（★ 核心场景）
  操作：
    cd core-app && docker compose down
    （此时 nginx 仍在跑，proxy_pass 指向已不存在的 174.44.0.100）
    cd scripts && ./build_containers.sh
  验证：verify_deployment.sh（含 Layer 5 代理链检查）
  假成功检测：build_containers.sh exit 0 但 app 还没绑好端口，NGINX 返回 502

场景 6 — 部分清理：仅 compose down web-servers 再重部署
  操作：
    cd web-servers && docker compose down
    cd scripts && ./build_containers.sh
  验证：verify_deployment.sh

场景 7 — 网络拆除重建（--full 才执行）
  操作：
    docker compose down (两个项目)
    docker network rm cluster-network
    docker network create -d bridge cluster-network --subnet=174.44.0.0/16
    ./build_containers.sh
  验证：verify_deployment.sh
  假成功检测：网络重建后容器 IP 分配是否与 proxy_pass 一致

场景 8 — 快速连续部署
  操作：
    ./build_containers.sh &
    sleep 5
    ./build_containers.sh
    wait
  验证：verify_deployment.sh
  假成功检测：并发部署导致的状态不一致
```

**命令行参数：**
- `--full`：包含场景 7（破坏性，会删除网络）
- `--scenario N`：只运行指定场景
- `--timeout N`：每个场景的最大等待时间（默认 120 秒）
- `--keep-state`：场景间不清理（累积残留状态测试）

**输出格式：**
```
═══ Scenario 5/8: Partial cleanup (core-app only) ═══
[干扰] docker compose down in core-app/ ... done
[部署] build_containers.sh ... exit 0 (elapsed: 47s)
[验收] verify_deployment.sh ...
  Layer 2: [PASS] video-collector running
  Layer 2: [PASS] video-collector IP = 174.44.0.100
  Layer 3: [FAIL] granian not listening on :15000 inside container
  Layer 5: [FAIL] NGINX → App returns 502 Bad Gateway
[诊断] ── container state dump ──
  video-collector: running, IP=174.44.0.100, health=none
  last 5 log lines: ...
[结果] FAIL (1 pass, 2 fail, 0 warn)
```

**最终汇总：**
```
═══════════════════════════════════════
 Re-run Stress Test Summary
═══════════════════════════════════════
 Scenario 1 (Baseline):              PASS
 Scenario 2 (Idempotent re-run):     PASS
 Scenario 3 (Kill app container):    FAIL ← 重点标注
 Scenario 4 (Kill nginx container):  PASS
 Scenario 5 (Partial core-app down): FAIL ← 重点标注
 Scenario 6 (Partial web-servers):   PASS
 ───────────────────────────────────
 Result: 4/6 passed, 2 failed
═══════════════════════════════════════
```

### 4. ch08 测试（更简单，自包含）

ch08 没有代理链，只需验证 Flask app 在 8080 端口可达：

**verify_deployment.sh：**
- Layer 0: 前置条件
- Layer 1: 容器状态（uv-docker-app running）
- Layer 2: 内部健康（Granian 进程 + 端口 8080 监听）
- Layer 3: HTTP 探测（localhost:8080 返回 200）

**verify_rerun.sh：**
- 场景 1: 基线
- 场景 2: compose down + up 循环
- 场景 3: docker kill + 等自动重启
- 场景 4: 连续两次 compose up -d

### 5. 文档更新

**ch11 README.md：** 从目前的 stub（1 行标题）扩充为包含：
- 验收测试使用说明（何时用、怎么用）
- 测试场景一览表
- 输出示例（让读者知道期望看到什么）
- 已知问题提示（pipefail bug、healthcheck 状态）

**ch08 readme.md：** 在末尾追加测试段落

**WARP.md：** 在 "Testing & Linting Guidelines" 部分补充验收测试入口、命令参考

---

## 实施顺序

1. **lib_test_helpers.sh** — 先建工具库，后续脚本依赖它
2. **verify_deployment.sh (ch11)** — 主验收脚本，可以单独先用来验证现有环境
3. **verify_rerun.sh (ch11)** — 复跑压测，依赖前两个文件
4. **ch08 测试文件** — 两个自包含脚本
5. **文档更新** — README.md × 2 + WARP.md

## 验证方式

- 在 ch11-example-setup 目录下执行 `tests/verify_deployment.sh --diagnose`，确认能正确检测出当前环境状态
- 执行 `tests/verify_rerun.sh --scenario 5`，确认能复现并检测出"部分清理后假成功"
- 执行 ch08 的 `tests/verify_deployment.sh`，确认自包含运行正常
- 确认所有脚本 `shellcheck` 无明显警告（如果环境有 shellcheck）
- 确认 exit code 语义正确：PASS=0, FAIL=1, 前置条件不满足=2
