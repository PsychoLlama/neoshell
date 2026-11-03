# Vim-style commands, raised only for code run from the Neovim cmdline.

use neovim.nu *

# Quit the current window.
export def quit []: nothing -> nothing {
  neoshell ex {cmd: quit}
}

# Edit a file, or reload the current one.
export def edit [
  file?: path # Relative to the shell's directory, not Neovim's.
]: nothing -> nothing {
  let args = if $file == null { [] } else { [($file | path expand)] }
  neoshell ex {cmd: edit, args: $args, magic: {file: false}}
}

export alias q = quit
export alias e = edit
