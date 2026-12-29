# claude-inbox

Share a screenshot, photo, video or link from any iPhone app and an AI gets it. Videos arrive with a timestamped transcript and a sheet of 12 frames.

```
iPhone share button -> your server (over Tailscale) -> claude-inbox wait -> your AI session
```

- **iPhone:** the "Send to Claude" app (`ios/`) adds a share-sheet button. It works only while Tailscale is on, and holds no key: the server recognises your Tailscale login.
- **Server:** `inbox.py` downloads linked videos with yt-dlp, makes `frames.jpg` and transcribes on the CPU with faster-whisper.
- **AI:** a session runs `claude-inbox wait --json`, which returns when something is ready or failed.

A personal project, not made or endorsed by Anthropic. Download only videos you are allowed to.

## Set up

You need a Linux server with Python 3, ffmpeg and Tailscale, a Mac with Xcode, and a way to sign iPhone apps.

On the server, from a copy of this folder at `~/ServerApps/claude-inbox`:

```sh
python3 -m venv venv && venv/bin/pip install -r requirements.txt
mkdir -p items app ~/.config/systemd/user
(umask 077; openssl rand -hex 32 > token)     # key for scripts that cannot use the Tailscale login
# put your Tailscale login in claude-inbox.service, then:
cp claude-inbox.service ~/.config/systemd/user/
systemctl --user enable --now claude-inbox
tailscale serve --bg --https=6443 http://127.0.0.1:6978
```

Use `tailscale serve`, never `tailscale funnel`: funnel would put the inbox on the public internet.

On the Mac:

```sh
mkdir -p ~/.config/claude-inbox && cp config.example.sh ~/.config/claude-inbox/config.sh   # then fill it in
install claude-inbox ~/.local/bin/
```

## Command line

```sh
claude-inbox list --new --json
claude-inbox get ID
claude-inbox add https://www.instagram.com/reel/ABC/ --note "try this"
claude-inbox upload shot.png --note "fix this screen"
claude-inbox wait --json
claude-inbox fetch ID /tmp/item     # copy the files to this Mac
claude-inbox seen ID
claude-inbox retry ID
claude-inbox app                    # published iPhone app version
```

## iPhone app

Built with `swiftc` and no Xcode project. To use your own bundle ID, replace `com.bigbahar.sendtoclaude` in `ios/`.

```sh
ios/build.sh sim 1.0 1      # simulator build
ios/publish.sh 1.1          # build, sign and publish; the app then offers the update
```

Install `ios/build/publish/SendToClaude.ipa` the first time with your usual tool.

The app checks for updates when opened and in the background, and installs them from its own screen.
iOS alone decides whether "Claude" also shows up in the people row.

## Limits

- Links must be public and https. A page without a video arrives as a link only (`no_video`).
- Files: PNG, JPEG, MP4 and MOV up to 300 MB. The app turns other pictures into JPEG.
- Very long videos may arrive without a transcript.
- Nothing is deleted automatically. New files are refused when the server has under 5 GB free.
- If downloads start failing: `venv/bin/pip install -U yt-dlp`

Test: `venv/bin/python test_inbox.py`.

## License

[AGPL-3.0](LICENSE)
