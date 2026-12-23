# The rescue shell of Immortal. It lives in memory: what you save here is gone afterwards.
PROMPT='%F{cyan}immortal%f %F{white}%~%f %(?.%F{magenta}.%F{red})>%f '
HISTSIZE=1000
setopt interactive_comments hist_ignore_all_dups
bindkey -e
autoload -Uz compinit && compinit -D
zstyle ':completion:*' menu select
alias ls='ls --color=auto' ll='ls -l --color=auto' la='ls -la --color=auto' vim=nvim vi=nvim
status() { print -r -- "$(</run/immortal/status)" }
usb() { lsusb -tv 2>/dev/null }
drives() { lsblk -o NAME,SIZE,TRAN,MODEL,SERIAL,STATE }
kernel() { dmesg --color=always | tail -n ${1:-40} }
print -P '%BA small shell, in memory.%b Your files are on the drive that is out, so they are not here.
  %F{magenta}status%f  how it is going      %F{magenta}usb%f     what is plugged in     %F{magenta}kernel%f  its last messages
  %F{magenta}drives%f  the disks it sees    %F{magenta}btop%f    what is running        %F{magenta}nvim%f    an editor
  %F{magenta}exit%f    back to the screen before
'
