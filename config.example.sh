# Copy to ~/.config/claude-inbox/config.sh
INBOX_HOST=myserver                                  # ssh name of the server
INBOX_URL=https://myserver.my-tailnet.ts.net:6443    # its tailscale serve address
sign_app() { echo "put your own signing command here: $1 is the .app, $2 the .ipa to write" >&2; return 1; }
