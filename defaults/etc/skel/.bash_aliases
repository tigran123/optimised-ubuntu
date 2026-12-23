# Read by ~/.bashrc, which also takes the ls colours from ~/.dircolors.

alias ls="/bin/ls -F --color=auto"
alias l="ls -l --color=auto"
alias ll="ls -al --color=auto"
alias md="mkdir -p"
alias rd="rmdir"
alias j="jobs -l"
alias u="uname -a"
alias up='uptime -p'
alias ups='uptime -s'
alias df="df -Th"
alias r="fc -s"
alias cls="tput clear"
alias dis="objdump --disassemble"
alias od="od -Ax -tx4z -w16"
alias m="free -m"
alias pbcopy="xclip -selection c"
alias pbpaste="xclip -selection clipboard -o"
alias t='tty-clock -bc -f "%a, %e %b %Y %z"'
alias sshx='ssh -S none -4 -Y'
alias ipa='ip -4 a s up'
alias po='udisksctl power-off -b'
alias v='view'

export GREP_COLORS="ms=01;31:fn=1;33:ln=32:se=36"

# lsb [disk...] -- the disks with their sizes and models, and the total
lsb()
{
    local excl="1,7,254" out header prefix width bytes iec si
    out=$(lsblk -d -o name,size,model -e "$excl" "$@") || return
    printf '%s\n' "$out"
    header=${out%%$'\n'*}
    prefix=${header%%SIZE*}
    width=$(( ${#prefix} + 4 ))
    bytes=$(lsblk -bdno size -e "$excl" "$@" | awk '{s+=$1} END {printf "%.0f\n", s}')
    iec=$(numfmt --to=iec --round=nearest --format="%.1f" "$bytes")
    si=$(numfmt --to=si --round=nearest --format="%.1f" "$bytes")
    printf "TOTAL %*s (%sB decimal)\n" $(( width - 6 )) "$iec" "$si"
}

# kr <host> -- forget a host's ssh key, after it has changed
kr()
{
    ssh-keygen -f "$HOME/.ssh/known_hosts" -R "$@"
}

# pdfinfo, with every page size in millimetres as well as points
pdfinfo() (
    set -o pipefail
    command pdfinfo "$@" | LC_NUMERIC=C awk '
    /^Page([ \t]+[0-9]+)?[ \t]+size:/ && match($0, /[0-9]+(\.[0-9]+)? x [0-9]+(\.[0-9]+)? pts/) {
        m = substr($0, RSTART, RLENGTH)
        split(m, a, " ")
        printf "%s%s / %.2f x %.2f mm%s\n",
            substr($0, 1, RSTART - 1),
            m,
            a[1] * 25.4 / 72,
            a[3] * 25.4 / 72,
            substr($0, RSTART + RLENGTH)
        next
    }
    { print }
    '
)
