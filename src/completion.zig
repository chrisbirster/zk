const th = @import("thrawn");

/// Ask Thrawn for candidates at completion time. Keep names local to zk and
/// support the Bash 3.2 still supplied by macOS.
pub fn write(ctx: *th.Context) !void {
    const shell = th.completion.Shell.parse(ctx.args[0]) orelse return error.ExpectedBashZshOrFish;
    try ctx.stdout.writeAll(switch (shell) {
        .bash =>
        \\_zk_complete() {
        \\    local item
        \\    COMPREPLY=()
        \\    while IFS= read -r item; do
        \\        COMPREPLY+=("$item")
        \\    done < <(zk --thrawn-complete "${COMP_WORDS[@]:1:$COMP_CWORD}")
        \\}
        \\complete -F _zk_complete zk
        \\
        ,
        .zsh =>
        \\#compdef zk
        \\_zk_complete() {
        \\    local -a candidates
        \\    candidates=("${(@f)$(zk --thrawn-complete "${words[@]:1:$((CURRENT-1))}")}")
        \\    compadd -Q -- "${candidates[@]}"
        \\}
        \\if [[ $ZSH_EVAL_CONTEXT == *:loadautofunc* || $funcstack[1] == _zk ]]; then
        \\    _zk_complete
        \\else
        \\    compdef _zk_complete zk
        \\fi
        \\
        ,
        .fish =>
        \\function __zk_complete
        \\    set -l tokens (commandline -opc)
        \\    zk --thrawn-complete $tokens[2..-1] (commandline -ct | string collect --allow-empty)
        \\end
        \\complete -c zk -f -a '(__zk_complete)'
        \\
        ,
    });
}
