# Security

Please report security problems privately, not in a public issue: on GitHub, open this repository's **Security** tab and choose **Report a vulnerability**. Don't include your network key.

Fixes go into the latest version only.

## What it's designed to do
- Everything between machines goes over TLS 1.2 with a pre-shared key derived from the network key. Without the key, nothing can be read.
- Everyone with the network key can see everything the machines share. There are no separate accounts.
- Machines being watched only send. The Windows and Linux agents never act on anything a client says, and run under accounts with few rights.
- The cipher (`PSK-AES128-GCM-SHA256`) has no forward secrecy: someone who records traffic and later learns the network key could read it. Change the key if it may have leaked.
