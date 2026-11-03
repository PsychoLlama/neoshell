# Commands for talking to Neovim. Not exposed to interactive use; see the
# `neoshell` overlay in `config.nu`.

# Must match `OSC_CODE` in `lua/nushell/init.lua`.
const OSC_CODE = 5150

# Send an event to Neovim.
#
# Messages travel in-band as a private OSC sequence on the terminal, which
# Neovim parses out of the raw pty output, so they stay ordered with the
# rest of the terminal output.
#
# Subscribe from Lua with `require('nushell').on(event, fn)` or a `User`
# autocmd matching `Nushell:<event>`. Data is sent as msgpack; dates arrive
# as raw msgpack extension bytes.
export def "neoshell notify" [
  event: string # Event name.
  data?: any # Payload handed to subscribers.
]: nothing -> nothing {
  let payload = {event: $event, data: $data} | to msgpack | encode base64
  print -n $"\e]($OSC_CODE);($payload)\u{7}"
}

# Run an ex command in Neovim. Takes the same dict as `nvim_cmd()`.
# Handled while the cmdline integration is enabled.
export def "neoshell ex" [cmd: record]: nothing -> nothing {
  neoshell notify ex $cmd
}
