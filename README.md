# Ship

多模型协同全自动研发与上线工作流（Antigravity Skill）。

人类只需在两个节点介入：**「说出需求」** 和 **「方案拍板」**，其余从调研、双盲方案、交互审稿、契约派单写后端、前端编写与本地测试、PR 审查（最多 2 轮）、自动检查到合并发布与线上核实全自动闭环。

## 角色与异构模型分工

| 泳道角色 | 默认模型 / 通道 | 核心职责 |
| :--- | :--- | :--- |
| **主控（Tech Lead）** | 当前 `agy` 会话 | 摸底调研、主控方案、合成取舍、设计稿、接口契约、前端编写、本地测试、串联发布与线上核实 |
| **独立参谋 / 审稿** | `agy` 通道 `Gemini 4 Neon` 梯队（[`scripts/foil_gemini.sh`](./scripts/foil_gemini.sh)） | 背靠背独立方案 + 交互与文案审稿（主控为 Gemini 时可传 `--family claude` 切至 Claude 梯队） |
| **后端重工** | `Codex` 通道 `GPT-6.2 Astra → Sol → Reserve` 梯队（[`scripts/dispatch_backend.sh`](./scripts/dispatch_backend.sh)） | 按契约派活单编写成块后端代码并交回执（Codex 不可用时返回 `43`，由 `agy` 主控子智能体接管） |
| **PR 守门员** | `Codex GPT-6.2 Sol` 梯队 → `agy` 跨通道兜底（[`scripts/review_pr.sh`](./scripts/review_pr.sh)） | PR 代码审查，硬性上限最多 2 轮 |

模型优先级与降级链集中配置在 [`models.conf`](./models.conf)。

## 目录结构

```text
.
├── SKILL.md                  # 主控工作流与硬门禁规范
├── models.conf               # 模型路由与自动降级链配置
├── scripts/
│   ├── init_run.sh           # 初始化 .ship/<slug> 运行目录
│   ├── foil_gemini.sh        # 独立参谋 / UX 审稿脚本
│   ├── dispatch_backend.sh   # 后端派活单执行脚本
│   └── review_pr.sh          # PR 审查脚本（最多 2 轮）
└── templates/
    ├── 01-context.md
    ├── 02-synthesis.md
    ├── 04-work-order.md
    ├── review-schema.json
    └── ship-ops.md
```

## 安装与同步

将本仓库克隆或软链到 Antigravity 技能目录：

```bash
# 方式一：软链接（推荐，仓库内迭代即时生效）
ln -s /path/to/ship ~/.gemini/config/skills/ship

# 方式二：直接复制
cp -R /path/to/ship ~/.gemini/config/skills/ship
```

在 Antigravity 对话中使用 `/ship` 或描述需求时触发工作流，详见 [`SKILL.md`](./SKILL.md)。
