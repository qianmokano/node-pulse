# Changelog

The agent and the app are versioned separately.

## Agent (unreleased)

- The Linux installer accepts `PULSE_DOCKER=0` to keep the agent out of the `docker` group. Removing the
  user from the group by hand did not work, because the service still granted it.
- The agent no longer starts with the public placeholder token of `print-config`. If you still use it,
  generate a token with `pulse-agent token-gen` before you upgrade.
- The installers no longer save settings that the agent does not accept, such as a listen address without
  a port. Running the installer again could not correct them. `pulse-agent check-config --config <file>`
  checks a configuration by hand.
- Errors in the configuration file no longer print the affected line, which could put the token in the log.
- The agent no longer listens on all interfaces for `[::ffff:0.0.0.0]` unless `allow_all_interfaces` is `true`.
- The agent no longer starts with port 0, which gave it a different port after every start.

## App (unreleased)

- Removed one-click SSH: the SSH and Copy SSH Command buttons, the SSH target of a node and the terminal
  setting. The app no longer asks for automation permission. Nodes connected through an SSH tunnel are not affected.
- The install command is only offered for a listen address that the agent accepts.
- Custom links without `https://` now work, and invalid ones are reported in the node editor.
- SSH addresses without a host or with more than one are now reported as invalid.
- Fixed two SSH tunnels that start at the same time being able to get the same local port.
- Fixed a node still being polled at the pinned rate after another one was pinned in the node editor.
- Paused and restarting containers are no longer shown as stopped.

## App 0.3.1

- Content that scrolls under the top and bottom bars now fades out softly instead of showing through the
  text on the bars. The tabs and the offline notice in node details are on glass, which blurs what is behind them.

## App 0.3.0

- The app is now available in English and Traditional Chinese as well as Simplified Chinese. It follows
  the system language unless you choose another one in Settings › General and Alerts.

## App 0.2.0

- App updates are now handled by Sparkle. The app checks for updates in the background and can
  download and install a new version from the update alert. Settings › 关于 shows the current version,
  automatic check and download switches, and a manual check button.

## App 0.1.1

- Added an app icon and a matching menu bar and panel icon.
- SSH now opens in the system's default terminal unless you pick one in Settings. Added Otty.
  If the default is Warp, Terminal is used, because Warp cannot be told to run a command.
  Terminal is also used when the terminal you picked is not installed.
- The panel now fits its content. Quit moved from the footer to the gear menu.
- Normal metrics now share the icon's blue, so only high values stand out in orange or red.
- The CPU chart on each card is labeled and scales to its recent peak.
- Fixed the SSH button failing with a syntax error when iTerm2 is installed as `iTerm.app`.
- Error messages no longer show a green check mark, and stay visible longer.
- Fixed menu bar numbers and alerts using old values after the panel was closed.
- Offline nodes now show the reason and the age of their last values, which are dimmed.
- Node details no longer show old values as live after the panel is reopened.
- Fixed a deleted node still sending an offline alert if it was being refreshed.
- Fixed an edited node being shown offline by a request sent before the edit.
- Live values now resume right after a successful retry, instead of up to 30 seconds later.
- Fixed constant reconnecting when the address answers with something other than node data.
- Fixed false offline states while an SSH tunnel is still starting.
- SSH nodes that take longer than 20 seconds to connect can now come online.
- Fixed a false SSH timeout after the Mac wakes from sleep.
- Fixed SSH tunnels left running after quitting or switching a node away from SSH.
- Fixed an SSH tunnel getting stuck for good after its agent had been down for several hours.
- Offline and high CPU alerts now need the problem to last at least 15 seconds, so one failed request,
  such as right after the Mac wakes, no longer alerts.
- A node whose agent answers but stopped collecting now shows as offline after two minutes. This includes
  agents older than 0.1.2, which never updated their values.
- A node list that cannot be read is now kept as a separate file instead of being overwritten.
- Failing to store a token in the Keychain now shows an error instead of saving the node without it.
- Fixed SSH and Copy Address using the port as part of the host for addresses without `http://`.
- Changing a node's address now clears the values and chart of the old machine.
- Fixed a node going offline again after a successful retry while its live connection was stuck.
- Clicking SSH again while the terminal has not responded now says what it is waiting for.
- The app no longer freezes while the terminal opens or macOS asks for automation permission.
- An invalid SSH host now offers to edit the address.
- The load bar now accounts for the number of CPU cores.
- Refresh now reports its result once every node has answered or failed.
- Deleting a node now asks for confirmation.
- Colors in node details now follow the same rule as the cards, and match your alert thresholds.
- Node details always show disk usage at the top, also on machines with a GPU.
- Small text is larger, and processes and containers are now compact lists.
- Requests over plain HTTP or to private addresses no longer go through the system proxy, which could see
  the token.
- Fixed the Tailscale import loading forever when Tailscale's command line tool is not installed.
- Fixed false offline alerts for SSH nodes after the Mac wakes, by reconnecting their tunnels at once.
- Alerts are now sent once per problem, with a reminder every 6 hours, instead of every 10 minutes.
- Clearing a node's token now deletes it, instead of silently keeping the old one.
- An invalid port is now reported instead of being replaced with 9199.
- Changes that cannot be saved are now reported instead of being lost at the next launch.
- The start at login switch now shows the state in macOS, and says why it could not be turned on.
- Fixed temperature sensors with the same name showing the same value.
- Fixed the copied install command printing an error in zsh.
- An agent whose data the app cannot read is now shown as offline with the reason, instead of connecting
  forever.
- Fixed SSH tunnels failing or being left running when your SSH configuration shares connections with
  `ControlMaster`.
- Alerts now also appear while the app is active, such as with its settings open.
- The copied install command now uses the paths in the repository, and says what to do first.
- The Tailscale import marks machines that were already added instead of adding them twice.
- Changing an alert threshold or the terminal no longer reconnects all nodes.
- Disks or containers that the agent cannot read now show as not responding and turn the menu bar orange,
  instead of looking healthy and ending their alerts. Needs agent 0.1.3.
- Addresses starting with `HTTPS://` in capitals now work, and other schemes are reported as invalid.
- A node can no longer be saved without a valid address.
- The install command now requires a token that the agent accepts.

## Agent 0.1.3

- Container CPU now shows current usage instead of the average since the container started.
- `auto-tailscale` now also starts listening on the Tailscale IP when Tailscale comes up after the agent.
- The Linux installer now restarts a running agent, so upgrades take effect at once.
- A dead network mount or a hung `nvidia-smi` no longer freezes all metrics.
- `nvidia-smi` is tried again after a failure, for example when the driver was not ready at boot.
- Processes started after the agent now show their user and full command. Linux threads are no longer
  listed as processes.
- Traffic through VPN interfaces is no longer counted twice.
- Disk images are no longer listed as disks. On macOS this includes other read-only volumes.
- CPU temperature on Apple Silicon now uses all CPU sensors.
- `auto-tailscale` no longer mistakes an internet provider's address in 100.64.0.0/10 for Tailscale.
- Disks and containers that can no longer be read are now marked as such. Processes are dropped, instead of
  showing old values.
- A Docker daemon that is slow to answer is no longer reported as missing.
- The agent now stops within a few seconds even if a client stalls, and always exits when it cannot start,
  so that it is restarted.
- A stuck disk no longer delays the start of the agent by more than a few seconds.
- Spaces around the configured token are now ignored, instead of rejecting every request.
- Disks mounted at paths such as `/development` are no longer left out.
- An interface that appears or disappears no longer shows up as a burst of traffic.
- `auto-tailscale` now prefers Tailscale over other VPNs on macOS, and logs why it cannot listen.
- The installers now refuse invalid tokens, and report an agent that does not keep running.
- CPU temperature on Linux now covers the whole CPU, and is hidden instead of using an SSD's sensor.
  Mainboard sensors are used only without a better one.
- Traffic is no longer counted again on bridges, bonds and VLANs.
- The installers now say when a given token is not used because a configuration already exists.
- A device mounted at several paths is listed once, so Linux no longer shows `/tmp` and `/var/tmp` as disks.
  This includes ZFS datasets.
- Disk usage on Linux now matches `df`, instead of counting space reserved for root as used.
- Removable drives that Linux desktops mount in `/run/media` are now listed.
- Containers are now found when another Docker tool left an unused socket behind.
- The macOS installer now waits for the old agent to stop, so an upgrade no longer leaves it stopped.

## Agent 0.1.2

- Fixed metrics staying frozen at the values collected when the agent started.
- Added live whole-machine power on Apple Silicon.
- CPU and Neural Engine power are hidden when macOS does not refresh them often enough, instead of
  showing 0 W.
- Fixed GPU power being counted twice on some chips.

## Agent 0.1.1

- `auto-tailscale` now also listens on `127.0.0.1`, for SSH tunnels.
- The agent now stops promptly while clients are connected.

## App 0.1.0

- Initial version, together with agent 0.1.0.
