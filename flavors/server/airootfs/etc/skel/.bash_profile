[ -f ~/.bashrc ] && . ~/.bashrc
if [ "$(tty)" = /dev/tty1 ] && [ ! -e /tmp/.fiordland-install-ran ]; then
  touch /tmp/.fiordland-install-ran
  sudo fiordland-install
  printf '\n  Run \e[1msudo fiordland-install\e[0m to start the installer again.\n\n'
fi
