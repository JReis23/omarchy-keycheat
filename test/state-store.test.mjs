import { spawnSync } from "node:child_process"
import {
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join } from "node:path"
import { test } from "node:test"
import assert from "node:assert/strict"
import { fileURLToPath } from "node:url"

const root = dirname(dirname(fileURLToPath(import.meta.url)))
const script = join(root, "state-store.py")

function runStore(args, input) {
  return spawnSync("python3", [script, ...args], {
    input,
    encoding: "utf8",
  })
}

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), "keycheat-state-test-"))
  try {
    fn(dir)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
}

test("read returns empty output when state file or directory does not exist", () => {
  withTempDir((dir) => {
    const stateBase = join(dir, "missing-state")
    const result = runStore(["read", stateBase, "omarchy", "keycheat.json"])
    assert.equal(result.status, 0, result.stderr)
    assert.equal(result.stdout, "")
    assert.equal(existsSync(stateBase), false)
  })
})

test("write creates directory and atomically round-trips state with strict permissions", () => {
  withTempDir((dir) => {
    const stateBase = join(dir, "state")
    const payload = JSON.stringify({ version: 1, screens: ["DP-1"], favourites: { omarchy: [], tmux: [] } }, null, 2) + "\n"

    const writeRes = runStore(
      ["write", stateBase, "omarchy", "keycheat.json"],
      JSON.stringify(payload) + "\n",
    )
    assert.equal(writeRes.status, 0, writeRes.stderr)

    const omarchyDir = join(stateBase, "omarchy")
    const stateFile = join(omarchyDir, "keycheat.json")
    assert.equal(lstatSync(omarchyDir).mode & 0o777, 0o700)
    assert.equal(lstatSync(stateFile).mode & 0o777, 0o600)
    assert.deepEqual(readdirSync(omarchyDir), ["keycheat.json"])

    const readRes = runStore(["read", stateBase, "omarchy", "keycheat.json"])
    assert.equal(readRes.status, 0, readRes.stderr)
    assert.equal(readRes.stdout, payload)

    // Second write overwrites atomically without leaving temporary files behind.
    const nextPayload = JSON.stringify({ version: 1, screens: [], favourites: { omarchy: ["SUPER + W|Close"], tmux: [] } }) + "\n"
    const writeRes2 = runStore(
      ["write", stateBase, "omarchy", "keycheat.json"],
      JSON.stringify(nextPayload) + "\n",
    )
    assert.equal(writeRes2.status, 0, writeRes2.stderr)
    assert.deepEqual(readdirSync(omarchyDir), ["keycheat.json"])
    assert.equal(readFileSync(stateFile, "utf8"), nextPayload)
  })
})

test("write and read refuse a symlinked state file without touching its target", () => {
  withTempDir((dir) => {
    const victim = join(dir, "victim.txt")
    writeFileSync(victim, "keep-me-untouched\n")

    const stateBase = join(dir, "state")
    const omarchyDir = join(stateBase, "omarchy")
    mkdirSync(omarchyDir, { recursive: true })
    const linkPath = join(omarchyDir, "keycheat.json")
    symlinkSync(victim, linkPath)

    const writeRes = runStore(
      ["write", stateBase, "omarchy", "keycheat.json"],
      JSON.stringify("{\"screens\":[\"DP-1\"]}\n") + "\n",
    )
    assert.notEqual(writeRes.status, 0)
    assert.equal(readFileSync(victim, "utf8"), "keep-me-untouched\n")
    assert.equal(lstatSync(linkPath).isSymbolicLink(), true)

    const readRes = runStore(["read", stateBase, "omarchy", "keycheat.json"])
    assert.notEqual(readRes.status, 0)
    assert.equal(readRes.stdout, "")
  })
})

test("write and read refuse a symlinked omarchy state directory", () => {
  withTempDir((dir) => {
    const victimDir = join(dir, "victim-dir")
    mkdirSync(victimDir)
    const victimFile = join(victimDir, "keycheat.json")
    writeFileSync(victimFile, "do-not-overwrite\n")

    const stateBase = join(dir, "state")
    mkdirSync(stateBase)
    symlinkSync(victimDir, join(stateBase, "omarchy"))

    const writeRes = runStore(
      ["write", stateBase, "omarchy", "keycheat.json"],
      JSON.stringify("{\"screens\":[\"DP-1\"]}\n") + "\n",
    )
    assert.notEqual(writeRes.status, 0)
    assert.equal(readFileSync(victimFile, "utf8"), "do-not-overwrite\n")

    const readRes = runStore(["read", stateBase, "omarchy", "keycheat.json"])
    assert.notEqual(readRes.status, 0)
    assert.equal(readRes.stdout, "")
  })
})

test("write and read refuse a symlinked state base directory", () => {
  withTempDir((dir) => {
    const victimBase = join(dir, "victim-base")
    mkdirSync(join(victimBase, "omarchy"), { recursive: true })
    const victimFile = join(victimBase, "omarchy", "keycheat.json")
    writeFileSync(victimFile, "untouched\n")

    const stateLink = join(dir, "state-link")
    symlinkSync(victimBase, stateLink)

    const writeRes = runStore(
      ["write", stateLink, "omarchy", "keycheat.json"],
      JSON.stringify("{\"screens\":[\"DP-1\"]}\n") + "\n",
    )
    assert.notEqual(writeRes.status, 0)
    assert.equal(readFileSync(victimFile, "utf8"), "untouched\n")

    const readRes = runStore(["read", stateLink, "omarchy", "keycheat.json"])
    assert.notEqual(readRes.status, 0)
    assert.equal(readRes.stdout, "")
  })
})

test("write refuses a non-regular target such as a directory", () => {
  withTempDir((dir) => {
    const stateBase = join(dir, "state")
    mkdirSync(join(stateBase, "omarchy", "keycheat.json"), { recursive: true })

    const writeRes = runStore(
      ["write", stateBase, "omarchy", "keycheat.json"],
      JSON.stringify("{}\n") + "\n",
    )
    assert.notEqual(writeRes.status, 0)
  })
})

test("write and read reject oversized state payloads", () => {
  withTempDir((dir) => {
    const stateBase = join(dir, "state")
    const huge = "x".repeat(70 * 1024)
    const writeRes = runStore(
      ["write", stateBase, "omarchy", "keycheat.json"],
      JSON.stringify(huge) + "\n",
    )
    assert.notEqual(writeRes.status, 0)

    mkdirSync(join(stateBase, "omarchy"), { recursive: true })
    writeFileSync(join(stateBase, "omarchy", "keycheat.json"), huge)
    const readRes = runStore(["read", stateBase, "omarchy", "keycheat.json"])
    assert.notEqual(readRes.status, 0)
    assert.equal(readRes.stdout, "")
  })
})
