import { spawnSync } from "node:child_process"
import { dirname, join } from "node:path"
import { test } from "node:test"
import assert from "node:assert/strict"
import { fileURLToPath } from "node:url"

const root = dirname(dirname(fileURLToPath(import.meta.url)))
const script = join(root, "bounded-run.py")

function runBounded(maxBytes, timeout, cmd) {
  return spawnSync(
    "python3",
    [script, "--max-bytes", String(maxBytes), "--timeout", String(timeout), "--", ...cmd],
    { encoding: "utf8" },
  )
}

test("passes through stdout when child exits cleanly within the byte cap", () => {
  const result = runBounded(1024, 5, ["python3", "-c", "print('SUPER + W → Close window')"])
  assert.equal(result.status, 0, result.stderr)
  assert.equal(result.stdout, "SUPER + W → Close window\n")
})

test("discards partial stdout when child exits non-zero", () => {
  const result = runBounded(1024, 5, [
    "python3",
    "-c",
    "import sys; sys.stdout.write('SUPER + W → Close window\\n'); sys.stdout.flush(); sys.exit(1)",
  ])
  assert.equal(result.status, 1)
  assert.equal(result.stdout, "")
})

test("enforces a hard byte cap even on output without newlines and discards stdout", () => {
  const result = runBounded(128, 5, [
    "python3",
    "-c",
    "import sys; sys.stdout.write('A' * 100000); sys.stdout.flush()",
  ])
  assert.equal(result.status, 75)
  assert.equal(result.stdout, "")
})

test("enforces the timeout and terminates a hung command without emitting partial output", () => {
  const result = runBounded(1024, 0.3, [
    "python3",
    "-c",
    "import sys, time; sys.stdout.write('partial\\n'); sys.stdout.flush(); time.sleep(10)",
  ])
  assert.equal(result.status, 124)
  assert.equal(result.stdout, "")
})

test("returns 127 and empty stdout when the executable is missing", () => {
  const result = runBounded(1024, 5, ["no-such-keycheat-command-xyz"])
  assert.equal(result.status, 127)
  assert.equal(result.stdout, "")
})
