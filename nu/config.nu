# Config for the nushell session managed by nushell.nvim.

$env.config.show_banner = false

# Hidden overlay for wiring up hooks. To use its commands interactively,
# activate it with `overlay use neoshell; overlay use zero` (re-raising
# `zero` so state you define stays in the user's overlay) and hide it again
# afterwards. Its commands only resolve from the next line on.
#
# Anything set on `$env` while the overlay is active belongs to it and
# vanishes when it's hidden, which is why the `config` changes below are
# kept explicitly.
overlay new neoshell
use neovim.nu *

# Lifecycle events, so Neovim knows when the shell is idle (safe to send a
# request) and when a request finished.
$env.config.hooks.pre_execution ++= [{|| neoshell notify exec }]
$env.config.hooks.pre_prompt ++= [
  {||
    neoshell notify prompt {exit_code: $env.LAST_EXIT_CODE}
    $env.NEOSHELL_REQUEST = null
  }
  # The cmdline overlay is only for the request that raised it. Hidden here
  # rather than at the end of the request, which an error would skip.
  {
    condition: {|| 'neoshell-cmdline' in (overlay list | where active).name }
    code: 'overlay hide neoshell-cmdline'
  }
]

# During a request, values aren't displayed in the terminal. If the request
# asked for it, they're sent back instead: rendered as text, as data, or
# both.
$env.config.hooks.display_output = {||
  let value = $in
  let request = $env.NEOSHELL_REQUEST?

  if $request == null {
    $value | table
  } else if $value != null {
    # Fields are left out rather than null, which Lua would see as `vim.NIL`.
    mut reply = {id: $request.id}
    if $request.render != null {
      $reply.text = $value | table --expand --width $request.render | into string
    }
    if $request.value {
      $reply.value = $value
    }
    neoshell notify output $reply
  }
}

# Neovim triggers API requests by sending U+E000 (private use, never typed),
# which runs the request file in the REPL's own engine state. That keeps
# `let`/`def`/`$env` changes and leaves a half-typed line alone.
$env.config.keybindings ++= [
  {
    name: neoshell_request
    modifier: none
    keycode: char_ue000
    mode: [emacs vi_insert vi_normal]
    event: {
      send: executehostcommand
      cmd: $"source ($env.NEOSHELL_DIR | path join request.nu | to nuon)"
    }
  }
]

overlay hide --keep-env [config] neoshell

# Vim-style commands for the Neovim cmdline (`cmdline.nu`), raised per
# request and hidden by the `pre_prompt` hook above.
#
# An overlay made here, or one already hidden, doesn't resolve its commands
# in the same parse that raises it. So this is a module, raised with
# `overlay use --reload` to recreate the overlay each time. That's cheap:
# the module is already parsed, so reloading only rebinds its names.
module neoshell-cmdline { export use cmdline.nu * }
