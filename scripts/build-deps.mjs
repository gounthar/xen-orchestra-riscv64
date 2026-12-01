// Build a workspace and its workspace dependencies in dependency order,
// without turbo (turbo ships no riscv64 binary). Keeps going on failure
// and prints one line per package, so a run maps every broken build.
// Usage: node .github/scripts/build-deps.mjs <workspace-name>...
//
// BUILT_LIST: file of workspaces already built by an earlier step; they are
// skipped (rebuilding runs their clean script and breaks dependants) and
// every success is appended to it.
// RETRIES: how many times a failed build is run again (default 0). On riscv64
// hardware Node corrupts its heap now and then, so a crash is not a build error.
import { execFileSync, spawnSync } from 'node:child_process'
import { appendFileSync, existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

const builtList = process.env.BUILT_LIST
const built = new Set(
  builtList !== undefined && existsSync(builtList) ? readFileSync(builtList, 'utf8').split('\n').filter(Boolean) : []
)
const build = location =>
  spawnSync('yarn', ['--cwd', location, 'run', 'build'], { stdio: 'inherit' }).status

const raw = execFileSync('yarn', ['--silent', 'workspaces', 'info', '--json'], { encoding: 'utf8' })
const info = JSON.parse(raw.slice(raw.indexOf('{')))

const order = []
const seen = new Set()
const visit = name => {
  if (seen.has(name)) return
  seen.add(name)
  if (info[name] === undefined) throw new Error(`unknown workspace: ${name}`)
  for (const dep of info[name].workspaceDependencies) visit(dep)
  order.push(name)
}
process.argv.slice(2).forEach(visit)

let failed = 0
for (const name of order) {
  const { location } = info[name]
  const pkg = JSON.parse(readFileSync(join(location, 'package.json'), 'utf8'))
  if (pkg.scripts?.build === undefined) continue
  if (built.has(name)) {
    console.log(`BUILD skip ${name} (built by an earlier step)`)
    continue
  }
  const start = Date.now()
  let status = build(location)
  let how = ''
  // The outputs are compared with a QEMU build afterwards, so retrying is safe.
  const retries = Number(process.env.RETRIES ?? 0)
  for (let i = 1; status !== 0 && i <= retries; i++) {
    status = build(location)
    how = status === 0 ? ` [ok on retry ${i}]` : ` [failed ${i} retries]`
  }
  const secs = Math.round((Date.now() - start) / 1000)
  console.log(`BUILD ${status === 0 ? 'ok  ' : 'FAIL'} ${name} (${secs}s)${how}`)
  if (status === 0) {
    built.add(name)
    if (builtList !== undefined) appendFileSync(builtList, name + '\n')
  } else failed++
}
console.log(`${order.length} workspaces in closure, ${failed} build(s) failed`)
process.exitCode = failed === 0 ? 0 : 1
