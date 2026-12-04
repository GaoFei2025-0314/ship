# 项目级 Ship 运维与发布约定（可选模板）

> 将本文件复制到任意业务仓库的 `.agents/ship-ops.md` 并按实际项目填写，`ship` 技能会自动读取并精确执行查线上、跑检查、发布与线上核实。

## 1. 查数据与查线上（阶段 1 摸底用）
- **线上域名 / 健康检查接口**：`https://example.com/api/health`
- **线上日志 / 监控查询命令**：`# 例如 wrangler tail / kubectl logs / Sentry CLI`
- **只读数据查询方式**：`# 例如只读库脚本或管理接口`

## 2. 本地门禁与自动检查（阶段 3 & 4 用）
- **主干分支名**：`main`
- **全量检查命令**：`pnpm lint && pnpm typecheck && pnpm test`
- **PR 合并策略**：`gh pr merge --squash --delete-branch`

## 3. 发布上线（阶段 4 用）
- **发布触发方式**：`auto-on-merge`（合并后由 GitHub Actions / Vercel 自动部署）或填入自定义命令
- **自定义发布命令（如非自动触发）**：`# 例如 pnpm run deploy:prod`

## 4. 核实线上（阶段 4 闭环验证用）
- **基础存活验证**：`curl -fsS https://example.com/api/health`
- **关键页面 / 业务冒烟验证**：`# 说明需要用浏览器或接口核实的关键路径`
