## Highlights

- **The launcher works out of the box.** The launcher starts with the desktop. Press Super+Space to open it, or find it in your apps.
- **Launchpad.** A new full-screen grid of all your apps, with pages, folders and search. Open it with Super+A or from the first place in the dock.
- **Home.** Widgets for the weather, the clock, your calendar and your music sit on the desktop. Right-click the desktop to add, move and resize them.
- **Plugins and themes.** The plugin service starts with the desktop. Plugins add answers to the launcher search and widgets to Home, and they can show live activities in the bar, such as a focus timer.
- **Screen sharing.** Browsers, OBS and video calls can share a screen, a window or a workspace through the new CrownOS portal.
- **CrownLink** starts with the desktop, so you can pair your phone in Settings.
- **Agent workspaces.** Each coding agent that uses computer use works on a workspace of its own, with its own cursor, so you can keep working. Watch an agent from Space Control or the bar, or take over its workspace: the agent waits until you give it back. A glow shows the screens where an agent acts.
- **AI apps follow your choice.** The AI level that you choose in the installer decides which AI apps the new system gets. Minimal adds voice dictation and voice enhancement. Advanced also adds the Suja assistant (on an NVIDIA GPU), screen memory, computer use for coding agents and the secrets manager. The installer saves the level in `/etc/crownos/ai.ron`. This update does not add AI apps to a system that is already installed.
- **Dictation** now uses Super+Ctrl (hold to talk), so Super+Space opens only the launcher. The words appear in the text field while you speak. A shortcut that you set yourself does not change.
- **Safer system updates.** An update does not start on a low battery without a charger, and the computer stays awake until the update ends. System Updates shows the restart that an update needs. After a rollback, CrownOS holds back the release that failed until you choose to try it again, and it removes the system copies that the rollback replaced.
- **Desktop services start reliably.** The desktop now starts `graphical-session.target`, so user services that need the desktop start with it. Each service that you enabled for `graphical-session.target`, such as `hypridle`, now starts in the CrownOS session. To stop a program that the desktop starts, add its name to `disabled_session_startup` in `~/.config/crownos/compositor.ron`.
- **Your settings follow new defaults.** Your files in `~/.config/crownos` now keep only the settings that you changed, so each update can change the others. The old full file stays next to it as `<section>.ron.before-layers`. Copies of the Kitty, fish, fastfetch, Starship and default app files from earlier releases that you did not change are replaced with the current ones.
- **Terminal.** Kitty uses Fira Code SemiBold at 13 pt with a background opacity of 0.7. fish starts without a greeting, and fastfetch shows the CrownOS crown.

The update restarts the computer.
