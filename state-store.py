#!/usr/bin/env python3
"""Symlink-safe, atomic state reader and writer for Keycheat.

Reads and writes `<state_base>/<subdir>/<filename>` while refusing any symlink
along the managed directory path or target file, using directory file
descriptors (`openat`/`mkdirat`/`renameat`) and `O_NOFOLLOW` so a planted
symlink can never redirect writes to an unrelated file.
"""

import errno
import json
import os
import secrets
import stat
import sys

MAX_STATE_BYTES = 64 * 1024
MAX_STDIN_BYTES = MAX_STATE_BYTES * 2 + 1024
DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC


def validate_component(name: str, label: str) -> None:
    if not name or "/" in name or "\x00" in name or name in (".", ".."):
        raise ValueError(f"invalid {label}: {name!r}")


def open_anchor_and_parts(state_base: str) -> tuple[int, list[str]]:
    if not os.path.isabs(state_base) or "\x00" in state_base:
        raise ValueError(f"state base must be an absolute path: {state_base!r}")

    normalized = os.path.normpath(state_base)
    home = os.environ.get("HOME", "")
    if home and os.path.isabs(home):
        home_norm = os.path.normpath(home)
        if normalized == home_norm or normalized.startswith(home_norm + "/"):
            anchor = home_norm
            rel = os.path.relpath(normalized, home_norm)
            parts = [] if rel == "." else rel.split("/")
            fd = os.open(anchor, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
            return fd, parts

    if normalized == "/tmp" or normalized.startswith("/tmp/"):
        rel = os.path.relpath(normalized, "/tmp")
        parts = [] if rel == "." else rel.split("/")
        fd = os.open("/tmp", os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
        return fd, parts

    rel = normalized.lstrip("/")
    parts = [p for p in rel.split("/") if p]
    fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    return fd, parts


def open_dir_chain(state_base: str, subdir: str, *, create: bool) -> int:
    validate_component(subdir, "subdir")
    cur_fd, base_parts = open_anchor_and_parts(state_base)
    parts = base_parts + [subdir]
    euid = os.geteuid()

    try:
        for index, part in enumerate(parts):
            validate_component(part, "path component")
            if create:
                try:
                    os.mkdir(part, 0o700, dir_fd=cur_fd)
                except FileExistsError:
                    pass
            next_fd = os.open(part, DIR_FLAGS, dir_fd=cur_fd)
            os.close(cur_fd)
            cur_fd = next_fd

            # Verify ownership on the final managed directory (and any directory
            # created under it) so we never write into a directory owned by
            # someone else.
            if index == len(parts) - 1:
                st = os.fstat(cur_fd)
                if not stat.S_ISDIR(st.st_mode):
                    raise OSError(errno.ENOTDIR, "state path is not a directory")
                if st.st_uid != euid:
                    raise PermissionError("state directory is not owned by current user")
        return cur_fd
    except Exception:
        os.close(cur_fd)
        raise


def verify_target_file(dir_fd: int, filename: str) -> None:
    try:
        st = os.stat(filename, dir_fd=dir_fd, follow_symlinks=False)
    except FileNotFoundError:
        return
    if stat.S_ISLNK(st.st_mode):
        raise OSError(errno.ELOOP, "refusing to overwrite symlink state file")
    if not stat.S_ISREG(st.st_mode):
        raise OSError(errno.EINVAL, "refusing to overwrite non-regular state file")
    if st.st_uid != os.geteuid():
        raise PermissionError("refusing to overwrite state file owned by another user")


def cmd_read(state_base: str, subdir: str, filename: str) -> int:
    validate_component(filename, "filename")
    try:
        dir_fd = open_dir_chain(state_base, subdir, create=False)
    except FileNotFoundError:
        return 0

    try:
        try:
            fd = os.open(
                filename,
                os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC,
                dir_fd=dir_fd,
            )
        except FileNotFoundError:
            return 0

        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode):
                raise OSError(errno.EINVAL, "state file is not a regular file")
            if st.st_uid != os.geteuid():
                raise PermissionError("state file is not owned by current user")
            chunks = []
            total = 0
            while True:
                chunk = os.read(fd, min(8192, MAX_STATE_BYTES - total + 1))
                if not chunk:
                    break
                total += len(chunk)
                if total > MAX_STATE_BYTES:
                    raise ValueError("state file exceeds maximum size")
                chunks.append(chunk)
            data = b"".join(chunks)
        finally:
            os.close(fd)
    finally:
        os.close(dir_fd)

    sys.stdout.buffer.write(data)
    sys.stdout.buffer.flush()
    return 0


def read_payload_from_stdin() -> bytes:
    line = sys.stdin.buffer.readline(MAX_STDIN_BYTES + 1)
    if not line:
        raise ValueError("empty state payload")
    if len(line) > MAX_STDIN_BYTES:
        raise ValueError("state payload exceeds maximum size")
    decoded = json.loads(line.decode("utf-8"))
    if not isinstance(decoded, str):
        raise ValueError("state payload must be a JSON string")
    payload = decoded.encode("utf-8")
    if len(payload) > MAX_STATE_BYTES:
        raise ValueError("state payload exceeds maximum size")
    return payload


def cmd_write(state_base: str, subdir: str, filename: str) -> int:
    validate_component(filename, "filename")
    payload = read_payload_from_stdin()
    dir_fd = open_dir_chain(state_base, subdir, create=True)
    tmp_name = None

    try:
        verify_target_file(dir_fd, filename)

        for _ in range(8):
            candidate = f".{filename}.{secrets.token_hex(8)}.tmp"
            try:
                tmp_fd = os.open(
                    candidate,
                    os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC,
                    0o600,
                    dir_fd=dir_fd,
                )
                tmp_name = candidate
                break
            except FileExistsError:
                continue
        else:
            raise OSError(errno.EEXIST, "could not create temporary state file")

        try:
            view = memoryview(payload)
            written = 0
            while written < len(payload):
                written += os.write(tmp_fd, view[written:])
            os.fsync(tmp_fd)
        finally:
            os.close(tmp_fd)

        verify_target_file(dir_fd, filename)
        os.replace(tmp_name, filename, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
        tmp_name = None

        try:
            os.fsync(dir_fd)
        except OSError:
            pass
    finally:
        if tmp_name is not None:
            try:
                os.unlink(tmp_name, dir_fd=dir_fd)
            except OSError:
                pass
        os.close(dir_fd)

    return 0


def main(argv: list[str]) -> int:
    if len(argv) != 5 or argv[1] not in ("read", "write"):
        sys.stderr.write(
            "usage: state-store.py <read|write> <state-base> <subdir> <filename>\n"
        )
        return 2

    _, action, state_base, subdir, filename = argv
    try:
        if action == "read":
            return cmd_read(state_base, subdir, filename)
        return cmd_write(state_base, subdir, filename)
    except Exception as exc:
        sys.stderr.write(f"state-store: {exc}\n")
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
