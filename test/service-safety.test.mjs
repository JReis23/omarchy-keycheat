import { readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { test } from "node:test"
import assert from "node:assert/strict"
import { fileURLToPath } from "node:url"

const root = dirname(dirname(fileURLToPath(import.meta.url)))
const serviceQml = readFileSync(join(root, "Service.qml"), "utf8")
const panelQml = readFileSync(join(root, "Panel.qml"), "utf8")

test("shell startup does not run the Neovim listing helper", () => {
  const onCompleted = serviceQml.match(/Component\.onCompleted:\s*\{([\s\S]*?)\n\s*\}/)
  assert.ok(onCompleted, "Component.onCompleted block not found in Service.qml")
  assert.equal(
    /reloadNvim|ensureNvimLoaded|nvimProcess\.running/.test(onCompleted[1]),
    false,
    "Component.onCompleted must not launch Neovim at shell startup",
  )
})

test("Neovim listing is loaded on demand when switching to the Neovim tab", () => {
  assert.match(panelQml, /onTabChanged:[\s\S]*?window\.tab === "nvim"[\s\S]*?ensureNvimLoaded\(\)/)
})

test("state persistence never writes through FileView.setText", () => {
  assert.equal(/\.setText\s*\(/.test(serviceQml), false)
  assert.match(serviceQml, /state-store\.py/)
})

test("every listing process runs through bounded-run.py and checks exit status before pruning", () => {
  const boundedCalls = serviceQml.match(/bounded-run\.py/g) || []
  assert.ok(boundedCalls.length >= 4, "expected bounded-run.py for binds, tmux, nvim, and border processes")

  const prunes = [...serviceQml.matchAll(/root\.pruneFavourites\("(omarchy|tmux|nvim)"\)/g)]
  assert.ok(prunes.length >= 6) // 3 in restoreState + 3 in process maybeFinish handlers
  assert.equal(
    /onStreamFinished:\s*\{[^}]*pruneFavourites/.test(serviceQml),
    false,
    "pruneFavourites must not run directly in onStreamFinished before exit status is checked",
  )
})
