### Nekox Privacy Policy

Effective date: 〔生效日期〕

This policy covers Nekox for iPhone. It is a remote client to see and control the coding agents on your own computer. Your computer runs Axon, and your phone connects to it directly. If you have joined several computers into a group and one cannot be reached, the phone connects to another one of the group.

**What we do not collect**

Nekox needs no account. The app contains no advertising, no analytics and no third-party crash reporting. We do not sell data and we do not track you.

**Between your phone and your computer**

The messages, photos and files you send, what you type in a terminal and your approvals go directly to your own computer. The replies of the agents, code and terminal contents come directly from there. None of it passes through a server of ours. The only exceptions are dictation, the voice assistant and notifications, as described below. By default, notifications pass through a relay that we run. The coding agents send content to their own providers under their own terms. That depends on how you set them up on your computer.

Photos that you choose from your library are sent as they are. The app does not remove information that is attached to such a photo, such as the place where it was taken.

Whether the connection is encrypted depends on the address you enter: `https` is encrypted, `http` is not. If you enter only an IP address of a local network or of Tailscale, the app uses `http`. For such private addresses the app also accepts a certificate that your computer has issued itself, unless you enter your own root certificate in the settings.

To stay in sync and to send notifications, the app also tells your computer a random device identifier, the push tokens for notifications and Live Activities, your mute settings, whether the app is in the foreground and which chat you are looking at.

**What is stored on your phone**

- Connection tokens, the Gemini key and the device identifier are kept in the system keychain and are not synced to other devices. Removing a saved computer in the app also deletes its token. Items in the keychain may stay on the phone after you delete the app and are used again if you reinstall it.
- Settings are kept in the app's own folder. They include the addresses and names of your computers, a root certificate you entered, recently used folders and whether you bought Pro.
- Drafts are kept there too, with text you have not sent and copies of attachments. Drafts older than 30 days are deleted the next time you open the app. Unfinished changes to queued messages stay until you finish or discard them.
- To have something to show at once, the app also keeps the latest overview: the names and network addresses of your computers, the titles, folders, states and last lines of your chats, queued messages and parts of terminal screens. It is deleted when you disconnect or switch to another computer.
- These three are included when you back up your phone, and are deleted from the phone with the app.
- Cached pictures and files, and copies made for sharing, are temporary and not part of a backup. They are cleaned automatically, and you can clear the cached pictures and files in the settings.

**Clipboard and sharing**

The app reads the contents of the clipboard only when you tap a button such as Paste. It writes to the clipboard when you tap Copy. A program in a terminal on your computer can also ask it to; the app then shows that something was copied. When you share or save something or open a link, the content goes to the app or website you choose.

**Dictation**

When you dictate, Apple's speech recognition processes the recording and may send it to Apple's servers. Nekox does not store recordings.

**Voice assistant (optional)**

The voice assistant uses Google's Gemini API and needs an API key of your own. You can enter the key in the app. If a key is already set up on your computer, the app fetches it automatically after connecting. The voice assistant is turned on by default, and its button appears once there is a key.

Before the first voice conversation, the app asks whether you agree to send conversations to Google. If you do not agree, nothing is sent. After you agree, your phone still connects to Google only when you start a voice conversation. It then sends the following directly to Google:

- the sound from the microphone during the conversation, and what you type in the conversation window;
- the names of your computers in Axon and whether they are online;
- the identifiers, titles, folders, states and agents of your chats, including the chat you are looking at;
- whatever is looked up to answer you or to act for you: your messages to the agents, their replies, actions and commands waiting for approval, the branch, file names and line counts of changes, and the titles, folders and last lines of earlier chats;
- error messages;
- news from the agents during the conversation, such as what is done or what is waiting for your approval. You can turn this off in the voice settings.

When you ask for it, the assistant can send messages, start chats, and approve or deny actions for you. Your API key is also sent to Google to identify you. The app does not send photos, files, full code changes or terminal screens to it. Google handles all this under the terms of the Gemini API.

To stop this, withdraw your consent in the settings: a conversation in progress ends at once, and you are asked again the next time. You can also turn the voice assistant off. Deleting the key in the app is not enough: if a key is set up on your computer, it is fetched again at the next connection.

**Notifications**

When you allow notifications, your phone registers with Apple and receives a push token. By default, notifications from your computer first go through a push relay that we run, and then through Apple's push service to your phone. Your computer sends nothing before a phone has registered. Delivery is not guaranteed. Live Activities show the title of the chat, the name of the computer and the current progress. While the app is open it also creates such notifications itself, on the phone. Notifications and Live Activities may be visible on the Lock Screen. You can turn them off in the system settings or in the app.

If you set up Bark on your computer, notifications pass through the Bark service you chose. The app does not connect to Bark itself.

**The push relay**

The relay runs on Cloudflare and is operated by us.

It receives:

- the push token of your phone; notifications and Live Activities each have their own;
- the title of the notification, up to 200 characters, which is the name of the chat and the name of the computer. The name of a chat is often the name of the project folder;
- the text of the notification, up to 160 characters. It is the last thing an agent said, the reason of an error, a message sent to you, or what you are asked to approve. The latter can be the exact command to be run or the path of a file, so it may contain sensitive information;
- identifiers of the chat, the approval and the question, the kind of agent, and the type and number of the event;
- for Live Activities also the state, up to 80 characters of text, the context use, the elapsed time and what is pending;
- the network address of the computer that sends the notification.

The connections are encrypted, but not end to end: the relay can see all of the above.

After handing a notification to Apple, the relay does not keep its title or text, and it writes no logs. To prevent misuse it stores three things: half of a hash of the push token, the day of the last push, and the number of pushes on that day. When there has been no push for more than 7 days, they are deleted the next time the relay handles a public push. Until Apple has accepted a new token, its hash and count are only in memory; they are cleared at the latest when the relay handles a push on the next day (UTC). The network address of the computer is used to limit the number of requests and is not written to storage: Cloudflare's rate limiting uses the address itself, and the relay keeps a hash of it in memory for a short time. Of an IPv6 address, only the first 56 bits are used.

If you do not want to use the relay:

- Turn off push alerts and Live Activities in the app's settings. The app then tells the connected computer to clear the tokens, so do this while connected.
- Or write `push_relay_url = "off"` into `~/.config/axon/config.toml` on each computer and run `axon service restart`. Unless another way to push is set up, that computer then sends no notifications.
- Or set up your own relay, your own APNs key or Bark on the computer. Our relay is then not used.

**Purchases**

Apple handles the purchase of Nekox Pro. When it starts, the app asks the App Store whether you bought it and which version you downloaded first (early users have Pro for free). It never sees your payment details and passes these answers to nobody.

**Permissions**

- Local network: to connect to your own computer.
- Camera: to scan the pairing QR code, and to take a photo that you send to an agent. Such a photo is not saved to your photo library, carries no location and goes directly to your own computer, like the pictures you choose.
- Microphone: for dictation and the voice assistant.
- Speech recognition: only for dictation.
- Add to Photos: only when you save a picture.
- Notifications: to tell you that an agent is done, has failed or is waiting for you.

**Children**

Nekox is a tool for developers and is not directed at children.

**Changes and contact**

When this policy changes, we update this page and the date above. For questions, contact Xinyi Deng, fingergohappy@gmail.com.
