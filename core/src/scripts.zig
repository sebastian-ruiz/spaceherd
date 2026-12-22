//! Shell scripts run on the machines herdr runs on.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// The `spaceherd` command for herdr panes, installed on every machine.
pub const cli = @embedFile("spaceherd-cli.sh");
/// Installs ($1 = install) or removes the `code` function in shell rc files.
pub const code_command = @embedFile("scripts/code-command.sh");
/// Downloads Microsoft's standalone `code` CLI to `cli_bin`.
pub const download_cli = @embedFile("scripts/download-cli.sh");
pub const cli_bin = "~/.config/spaceherd/bin/code";

/// Starts serve-web with the command in $c. It outlives the SSH connection,
/// and appends to the log: a second start fails on the busy port and must not
/// wipe the running server's log.
pub fn serveWebLine(arena: Allocator, port: i64) ![]const u8 {
    return std.fmt.allocPrint(arena, "nohup $c serve-web --host 127.0.0.1 --port {d}" ++
        " --connection-token-file ~/.config/spaceherd/vscode-token --accept-server-license-terms" ++
        " >> ~/.config/spaceherd/serve-web.log 2>&1 < /dev/null &", .{port});
}

/// Runs on an SSH machine for as long as the connection lasts, fed through
/// ssh's stdin. The machine owns the connection token, so every client shares
/// it; it comes back over the SSH channel.
pub fn remote(arena: Allocator, port: i64, code: []const u8) ![]const u8 {
    return std.mem.concat(arena, u8, &.{
        \\umask 077
        \\mkdir -p ~/.config/spaceherd/bin
        \\cat > ~/.config/spaceherd/bin/spaceherd <<'SPACEHERD_CLI'
        \\
        ,
        std.mem.trimEnd(u8, cli, " \t\r\n"),
        \\
        \\SPACEHERD_CLI
        \\chmod 755 ~/.config/spaceherd/bin/spaceherd
        \\f=~/.config/spaceherd/vscode-token
        \\[ -s "$f" ] || od -An -N24 -tx1 /dev/urandom | tr -d ' \n' > "$f"
        \\c=
        \\if command -v 
        ,
        code,
        " >/dev/null 2>&1; then c=\"",
        code,
        "\"\nelif [ -x " ++ cli_bin ++ " ]; then c=" ++ cli_bin ++ "\nfi\nif [ -n \"$c\" ]; then\n  ",
        try serveWebLine(arena, port),
        // What the machine is, for an install hint: system, distro, snap, CPU.
        \\
        \\else
        \\  printf "spaceherd-nocode:%s:%s:%s:%s\n" "$(uname -s)" \
        \\    "$( (. /etc/os-release && echo "$ID $ID_LIKE") 2>/dev/null)" \
        \\    "$(command -v snap >/dev/null 2>&1 && echo snap)" "$(uname -m)"
        \\fi
        \\echo "spaceherd-ready:$(cat "$f")"
        \\while sleep 3600; do :; done
        \\
        ,
    });
}
