# ward — adopted fish shorthand `we` — ward edit — an editor window on a floor, a task, or the task underfoot.
#
# Yours now: `ward shell adopt fish we` wrote it, and nothing in ward
# rewrites it unless you ask for we again by name. Track it, edit it,
# keep it. When ward's own definition moves on, `ward doctor` says so —
# `ward shell diff fish we` shows what changed, and re-running the
# adopt command takes ward's version.

function we --description 'ward edit: an editor window on a floor, a task, or the task underfoot'
    command ward edit $argv
end
