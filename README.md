### Spellfree

Spellfree is a little app I use to set up a fresh Debian 13 + KDE install exactly how I like it, then lock myself out of messing with it. Tick some boxes and hit Apply. It installs my apps, gets rid of the bloat, blocks YouTube, music sites, games, adult stuff and all the usual ways around blocks, and locks the browsers down. Then it throws away my sudo access and the GRUB editor for good. After that, all it can do is block more sites. The only way back is reinstalling from a USB stick, which I don't keep around.

To grab the latest version and run it:

```
curl -sLo spellfree https://github.com/sprinkleInTheAMPM/spellfree/releases/latest/download/spellfree-x86_64-linux && chmod +x spellfree && ./spellfree
```
