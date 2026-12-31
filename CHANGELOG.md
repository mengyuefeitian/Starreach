# Changelog

按版本记录提交内容。面向用户的说明见 GitHub Releases。

## 1.12.23

自 1.10.8 起共 87 个提交。

### 新增

- suggest bookmarks before history in the address bar, 1.12.23
- translation settings and auto translate for the Microsoft translator, 1.12.22
- let the user continue past a certificate error for this run, 1.11.153
- fall back to mirrors when the threat list download fails, 1.11.152
- ship the HaGeZi mini threat list with the app, 1.11.150
- translate with a bundled Microsoft translator extension, 1.11.145
- leave Dark Reader out of the recommended list, 1.11.144
- open an extension's settings page, 1.11.140
- advise using Immersive Translate without keys, 1.11.139
- keep VPN extensions out of the recommended list, 1.11.138
- load the recommended extensions from the Edge store, 1.11.137
- show extension details, 1.11.136
- run extensions on web pages, 1.11.60
- proxy extension network requests, 1.11.57
- run extension background pages, 1.11.50
- provide the chrome API to extensions, 1.11.38
- route extension messages, 1.11.34
- match and wrap content scripts, 1.11.30
- serve installed extension files, 1.11.22
- install extensions from the Edge store page, 1.10.23
- add the extension center to debug builds, 1.10.22
- install extension packages, 1.10.21
- keep the installed extension list, 1.10.18
- read extension manifests, 1.10.16
- reject unsafe extension archives, 1.10.14
- verify extension packages, 1.10.13
- translate English pages into Chinese from the web menu, 1.10.10

### 修复

- mark an accepted page insecure while it is still loading, 1.11.158
- stop the engine remembering accepted certificates, none in private tabs, 1.11.157
- keep a certificate allowance to the page the user accepted, 1.11.156
- keep the threat warning confirm buttons above the toolbar, 1.11.155
- keep the certificate details until the warning is shown, 1.11.154
- keep the threat rule totals in step after an update, 1.11.151
- block with the downloaded threat list and let the manual update finish, 1.11.149
- one way back on extension pages and keep the list position, 1.11.148
- keep the refresh hint when the bundled translator is turned off, 1.11.147
- keep the translator click on its page and follow the built-in behaviour, 1.11.146
- fill the row before cutting a long extension name, 1.11.143
- keep the Microsoft mark visible on long recommended names, 1.11.142
- detect page languages so translator language rules work, 1.11.141
- pause page translation follow-up while the tab is not selected, 1.11.135
- keep translating content the page loads later, 1.11.134
- let refreshed pages go, ask again about editors, redraw the ad count, 1.11.133
- keep the spare room for short results small when the app is full, 1.11.130
- finish the ad count on self-renaming pages, reload after a renderer exit, 1.11.129
- count short results, report the first tab change, announce restored pages, 1.11.127
- leave pages and requests alone while no extension can use them, 1.11.124
- do not let reports, silent adverts or editors upset which tabs stay, 1.11.122
- cap pages that only might hold work, keep media played partway, 1.11.119
- keep dragged pages that ask to be warned before closing, 1.11.117
- let untouched pages that listen for beforeunload be dropped, 1.11.116
- keep more pages that hold the user's work, 1.11.115
- say when an extension's page is not opened, 1.11.103
- keep at most ten pages open while an extension is on, 1.11.100
- keep an extension's own requests out of its page patches, 1.11.99
- keep the list of taken extension files bounded, 1.11.98
- tell users what extensions can and cannot do, 1.11.97
- keep extensions from closing the user's tabs, 1.11.91
- tell both sides when an extension message is refused, 1.11.84
- keep extension storage savable after it is cleared, 1.11.79
- keep extension sessions alive across quick navigations, 1.11.77
- keep web pages from using extensions they stole the key of, 1.11.71
- keep extensions running after document.open(), 1.11.65
- let the engine reuse and release extension scripts, 1.11.64
- stop extension files from filling the app's memory, 1.11.63
- stop extensions from pinning every page they ran on, 1.11.62
- close the mapped-address bypass in the extension proxy, 1.11.59
- make extension backgrounds work on ArkWeb, 1.11.56
- keep extension backgrounds alive through shared stalls, 1.11.53
- close page sessions and never drop stored data, 1.11.49
- match Chrome message semantics and bound extension storage, 1.11.46
- bound waiting messages and keep live sessions, 1.11.37
- keep extension files inside their wrapper, 1.11.33
- refuse unproven extension page requests, 1.11.29
- keep damaged extension lists and limit manifest work, 1.11.21
- show the extension store with its supported user agent, 1.10.26
- do not clear the extension list when reading it fails, 1.10.20
- report a failed save of the extension list, 1.10.19
- state every requested permission to the user, 1.10.17
- reject archive names the unpacker would truncate, 1.10.15
- stop translating closed tabs and report skipped text, 1.10.12
- say when a long page is only partly translated, 1.10.11
- drop the unused web native messaging permission, 1.10.9

### 其他

- ignore every copy of a build profile and all signing material
- stop tracking the module build profile
- a discarded tab releases its ports and quota too
- set the version to 1.11.17
