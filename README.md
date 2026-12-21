# Codex CLI Docker

将 OpenAI 官方稳定版 CLI 和原版 Linux x64 运行资源打包为单平台镜像。仅支持 `linux/amd64`。这是独立打包项目。代码不包含账号、项目、主机密钥或预设配对信息。

## 运行

先选定下方发行记录中的摘要。示例假定当前目录下已有可写的 `workspace` 目录和只含授权公钥的 `authorized_keys` 普通文件。不要挂载私钥。公钥文件的属主需为 root 或 UID 99，建议权限 0644，由 Docker 只读挂载。请确保 UID 99 可以读取。工作目录须允许 99:100 按需读写。

```bash
docker volume create codex-home
docker run -d --name codex-cli --hostname=Unraid \
  --platform linux/amd64 --user 99:100 --read-only \
  --cap-drop ALL --security-opt no-new-privileges \
  --tmpfs /tmp:rw,nosuid,nodev,mode=1777 \
  --mount type=volume,src=codex-home,dst=/home/codex \
  --mount "type=bind,src=$PWD/workspace,dst=/workspace" \
  --mount "type=bind,src=$PWD/authorized_keys,dst=/etc/ssh/codex_authorized_keys,readonly" \
  -e CODEX_WORKDIR=/workspace -p 127.0.0.1:2222:2222 \
  ghcr.io/countott/codex-cli-docker@sha256:a7a32723e7e884b0c8e871526550863c96257867bff8dc77e844109587e3c46d
```

只把容器内 2222 映射至回环地址。请按实际网络边界决定如何访问。容器主机名用于提供显示名线索，设备最终显示名由官方客户端和已保存身份决定。设置容器主机名不会更改宿主机名。

| 项目 | 值与行为 |
| --- | --- |
| 用户 | codex，UID 99，主组 GID 100 |
| HOME | `/home/codex`，整个目录持久化，同一卷只供一个容器使用 |
| CODEX_HOME | `/home/codex/.codex`，保留登录、配置、身份和会话 |
| CODEX_WORKDIR | 默认 `/workspace`，可传入已有绝对路径，例如 `-e "CODEX_WORKDIR=/workspace/test space"`。启动服务和 SSH shell 会切到这里。Docker exec 另用 `-w` 指定目录 |
| CODEX_DAEMON_UMASK | 托管服务启动时的创建掩码。未设置时为 `077`，支持 `077`、`022`、`002` 和 `000`。空值或其他值会报错。 |
| SSH | 只允许 codex 公钥，禁用密码、root、代理、TCP 和 X11 转发。允许本地 Unix socket 转发和 internal-sftp |
| SSH 主机密钥 | `/home/codex/.ssh/ssh_host_ed25519_key`，缺失才生成。首次连接前通过可信渠道核对指纹 |
| 入口 | `/usr/bin/tini -g -- /usr/local/bin/entrypoint serve`，前台服务为 sshd |
| 浏览器 | `PLAYWRIGHT_BROWSERS_PATH=/opt/browsers`，`NODE_PATH=/opt/browser/node_modules`，Node 可用 `require("playwright")` |

全新命名卷使用镜像内目录的权限。已有卷或绑定目录需提前保证 UID 99 有权限，主机私钥权限应为 0600，目录不应允许其他人写入。入口不会递归修改属主，也不会重写已有配置。请为 daemon 的独立包和会话留足空间，持久卷需要允许执行。缺失配置才创建 `on-request`、`workspace-write`、工作沙箱禁网和关闭启动更新检查的默认值。工作沙箱和 SSH shell 的权限不同。容器联网仍用于登录和服务通信，内核的用户命名空间、seccomp 等限制可能使沙箱拒绝运行，需在目标环境实测。不要将不受信任的网页或代码视为已被此容器完全隔离。

### 选择协作权限

默认保留 `077`。如需组内协作，可在运行参数中添加 `-e CODEX_DAEMON_UMASK=002`。在所有可访问写入路径的用户都可信时才考虑 `000`。选择更宽的掩码前，`HOME` 和 `CODEX_HOME` 必须是当前用户拥有的真实目录，权限均为 `0700`。请先核对各挂载和私有数据的访问范围。

这个选项由镜像的 `start-codex` 在启动或冷更新托管服务时应用，作用于该服务及继承其掩码的子进程。它覆盖服务能写入的所有位置，包括持久卷内部。即使上层目录限制了访问，内部文件仍可能带有较宽的权限。不同容器使用相同 UID 时不能靠 `0700` 互相隔离。入口初始化、SSH 密钥创建和 SSH 服务保留原有掩码。SSH 内运行 `start-codex` 也可取得此设置，普通 SSH 命令、SFTP 和独立的 `docker exec` 命令各自决定创建权限。

按常规请求创建 `0666` 文件和 `0777` 目录时，`000` 保留这两种权限。目录的 setgid 位取决于父目录和文件系统。应用显式指定的权限、默认 ACL 和移动已有文件都会影响结果。此选项不会更改旧文件或重启已运行的 daemon。更新容器环境后需要重建容器，切勿让两个实例同时使用同一个 Home。下方首次发布的历史镜像尚不支持此选项。

### 可选的 root 服务模式

默认入口以 `99:100` 运行。在所有写入者、任务和依赖都可信的环境中，如确实需要托管服务和它直接启动的进程使用 UID 0，可将上面示例的用户改为 `--user 0:100`，同时加上下列参数。保留只读根文件系统、`--cap-drop=ALL`、`no-new-privileges`、临时目录和原公钥挂载。请先在宿主机创建两个独立的真实目录，均为 `0700`，其中服务目录属主为 UID 0，SSH 目录属主为 UID 99。

```bash
-e CODEX_ROOT_SERVICE=1 -e HOME=/root -e CODEX_HOME=/root/.codex \
--cap-add=DAC_OVERRIDE --cap-add=SETUID --cap-add=SETGID --cap-add=KILL \
-v /path/to/service-home:/root:rw -v /path/to/ssh-home:/home/codex:rw
```

两个挂载替换原单一的 Home 挂载。服务目录允许执行，已有的 `.codex` 目录也须由 UID 0 持有且权限为 `0700`。单独指定 UID 0 或单独打开开关都会被拒绝。入口只为 SSH 子进程切换到 UID 99 并清空附加组。SSH 仍只接受 codex 公钥，主机密钥在 SSH 目录中保存。请通过 `docker exec -it codex-cli codex-pair` 管理服务登录和配对，SSH 用户拥有独立的配置。

迁移前停服并备份。核实旧 Home 中的配置、可执行文件、插件和符号链接均可信，再将需要的状态复制到独立服务目录，保留原件。仅将 SSH 主机密钥移交独立的 SSH 目录。避免让其他账号写入服务目录。此模式能越过可达挂载中的常规文件权限，可能读取密钥或修改其他服务的配置。请谨慎限制挂载和可执行任务的来源。官方 CLI、其沙箱规则和每个挂载的读写属性保持原样。

## 登录与维护

```bash
docker exec codex-cli ssh-keygen -lf /home/codex/.ssh/ssh_host_ed25519_key.pub
docker exec -it codex-cli codex login --device-auth
docker exec -it codex-cli start-codex
docker exec -it codex-cli codex app-server daemon version
docker inspect --format '{{.State.Health.Status}}' codex-cli
```

未登录时 SSH 保持可用，每 15 秒检查登录状态。登录后启动官方托管 daemon，沿用已保存的远程控制选择。首次启动由官方命令安装当前 CLI 的包。仅在确实需要配对时交互执行 `docker exec -it codex-cli codex-pair`，按提示分别确认登录、开启远程控制及请求配对码。请勿将交互输出重定向至日志或 CI。

升级前结束任务并备份整个 home。只有容器冷启动且 SSH 尚未开放时才允许同步已停止的旧版 daemon。脚本检查已装清单和官方帮助，必要时使用 `codex app-server daemon update --from-cli --yes`，再检查 `daemon version` 的 CLI、托管包和运行版本。已运行的不同版本、比镜像新的包、未知格式或启动失败都会报错，不主动清理身份或会话。登录发生在容器启动之后且旧版待同步时，先停止工作，再重启容器。入口不执行在线升级。

健康检查每 30 秒读取 SSH 横幅。等待登录时只需 SSH 可用，托管服务启动后还检查实际版本。出现 unhealthy 时先看通用错误，再进入终端检查 `codex login status` 和 `codex app-server daemon version`，不要公开含敏感信息的日志。

## 构建与更新

- GitHub 托管 Ubuntu 运行器在默认分支 main 收到构建输入变更后运行，也支持 Actions → Image → Run workflow。PR 使用只读权限，仅构建和测试。流程直接按提交 SHA 获取公开源码，无第三方 Action。发布仅使用 GitHub 自动提供的令牌。
- 每六小时检查一次，UTC 00:23、06:23、12:23、18:23。调度可能延迟，公开仓库 60 天无活动可能[被 GitHub 停用定时任务](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/disable-and-enable-workflows)。检查 Actions 记录，必要时 Enable workflow，再在 main 手动运行一次。
- [OpenAI 稳定发行](https://github.com/openai/codex/releases/latest)须与 npm 的 @openai/codex latest 及 Linux x64 别名一致。验证严格三段式版本、源地址、两个包的 npm SHA-512 和发行 SHA-256、布局及可执行文件。保留完整 vendor 树、code-mode host、bwrap、rg 和语音资源。发行不同步、布局不兼容、版本倒退或测试失败时停止发布。
- 自动跟踪仅覆盖 Codex 稳定版。Node 24 Debian 13 slim 按架构摘要固定，系统包使用 Debian 快照（引导 CA 证书使用 Debian 当前签名源），实际清单在 `/opt/debian-packages.txt`。Playwright 1.66.0 由 npm 锁文件固定，安装匹配的 Chromium headless shell。维护者需定期评估基础镜像、快照与浏览器安全更新。
- 相同版本和输入跳过构建。修改打包文件可产生同版新修订。工作流串行发布，推送前核对 main 与已发布状态。测试通过后推送同一本地镜像到 `版本-r运行号.尝试号` 和 `latest`。新 runner 在空 Docker 配置下按摘要拉取并重跑冒烟测试。首次发布需单独确认 GHCR 包为 Public。手动运行在无变更时也会重做匿名验证。
- 生产使用摘要固定版本。标签可以移动。回滚时先结束任务，使用以前的摘要和与之匹配的卷备份，避免旧版读取已迁移的数据。若仅推送了版本标签，先检查注册表和失败记录再恢复 latest。切勿通过删除已有身份或密钥排错。

## 发行记录

构建、测试与匿名验证见 [Image 工作流](https://github.com/countott/codex-cli-docker/actions/workflows/image.yml)。镜像 OCI 元数据记录上游版本、打包提交和源码仓库。官方 CLI 原版 LICENSE、NOTICE 及组件声明均随包保留。

### 首次发布

| 项目 | 记录 |
| --- | --- |
| CLI 与平台 | 0.178.0 · linux/amd64 |
| 版本标签 | `ghcr.io/countott/codex-cli-docker:0.178.0-r8.1` |
| 不可变引用 | `ghcr.io/countott/codex-cli-docker@sha256:a7a32723e7e884b0c8e871526550863c96257867bff8dc77e844109587e3c46d` |
| 打包提交 | [6b6df49ebfa3986cc99486a89fa2da28a6a4ded0](https://github.com/countott/codex-cli-docker/commit/6b6df49ebfa3986cc99486a89fa2da28a6a4ded0) |
| 证据 | [构建与发布](https://github.com/countott/codex-cli-docker/actions/runs/50072921838/job/154372906600) · [无登录拉取与运行](https://github.com/countott/codex-cli-docker/actions/runs/50072921838/job/154374725636) · [公开包](https://github.com/countott/codex-cli-docker/pkgs/container/codex-cli-docker) |

本次在只读根目录、移除全部 capabilities、no-new-privileges、可写 /tmp 和独立命名卷下完成 SSH、SFTP、Chromium、重启保留及未登录检查。发布前还在断网容器中验证了官方 daemon 从 0.177.0 同步到 0.178.0。真实登录、配对、设备名、既有会话兼容性与宿主机沙箱支持需在部署环境确认。
