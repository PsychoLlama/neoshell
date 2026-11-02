# Config for the nushell session managed by nushell.nvim.

$env.config.show_banner = false

# Commands for talking to Neovim, hidden from interactive use. API calls
# activate it with `overlay use neoshell; overlay use zero` (re-raising
# `zero` so state they define stays in the user's overlay) and hide it again
# afterwards.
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

overlay hide neoshell
