# Config for the nushell session managed by nushell.nvim.

$env.config.show_banner = false

# Commands for talking to Neovim, hidden from interactive use. To use them,
# activate it with `overlay use neoshell; overlay use zero` (re-raising
# `zero` so state you define stays in the user's overlay) and hide it again
# afterwards.
#
# Anything set on `$env` while the overlay is active belongs to it and
# vanishes when it's hidden, which is why the `config` changes below are
# kept explicitly.
overlay new neoshell

# Must match `OSC_CODE` in `lua/nushell/init.lua`.
const OSC_CODE = 5150

# Neovim drops larger OSC sequences silently (measured ~133KB).
const MAX_PAYLOAD_BYTES = 128kb

# Send an event to Neovim.
#
# Messages travel in-band as a private OSC sequence on the terminal, which
# Neovim picks up with a `TermRequest` autocmd, so they stay ordered with
# the rest of the terminal output.
#
# Subscribe from Lua with `require('nushell').on(event, fn)` or a `User`
# autocmd matching `Nushell:<event>`. Data is sent as msgpack; dates arrive
# as raw msgpack extension bytes.
def "neoshell notify" [
  event: string # Event name.
  data?: any # Payload handed to subscribers.
]: nothing -> nothing {
  let payload = {event: $event, data: $data} | to msgpack | encode base64
  let size = $payload | str length | into filesize
  if $size > $MAX_PAYLOAD_BYTES {
    error make {
      msg: $"Event payload too large: ($size) encoded, limit is ($MAX_PAYLOAD_BYTES)"
      label: {text: "this data", span: (metadata $data).span}
      help: "Write large data to a file and send its path instead."
    }
  }

  print -n $"\e]($OSC_CODE);($payload)\u{7}"
}

# Lifecycle events, so Neovim knows when the shell is idle (safe to send a
# request) and when a request finished.
$env.config.hooks.pre_execution ++= [{|| neoshell notify exec }]
$env.config.hooks.pre_prompt ++= [
  {||
    neoshell notify prompt {exit_code: $env.LAST_EXIT_CODE}
    $env.NEOSHELL_REQUEST = null
  }
]

# During a request, values aren't displayed in the terminal. If the request
# asked for it, they're rendered and sent back instead.
$env.config.hooks.display_output = {||
  let value = $in
  let request = $env.NEOSHELL_REQUEST?

  if $request == null {
    $value | table
  } else if $value != null and $request.render? != null {
    let text = $value | table --expand --width $request.render | into string | ansi strip
    neoshell notify output {id: $request.id, text: $text}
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
