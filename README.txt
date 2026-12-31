BAY PC SETUP

Sets up a freshly reset Windows 11 PC for TrackMan Performance Studio (TPS).
Unofficial. Not made or supported by TrackMan. Use at your own risk.

Sign in to the bay's own administrator account first.
Never run the real setup on your own computer or on a bay that is in use.

1. Keep the internet connected and the iO unplugged.
2. Download into the Downloads folder (do not open them):
     - TPS, from TrackMan's support site
     - the Nvidia STUDIO driver, from nvidia.com
3. Right-click Start, choose Terminal, paste this line and press Enter:

     iex (irm https://raw.githubusercontent.com/Managedgamer/bay-pc-setup/main/get.ps1)

   It downloads these files and shows a preview. No settings change.
4. Read the preview, then double-click "2 - RUN SETUP" in the folder that
   opens. Answer the questions, click through the TPS installer, walk away.
5. The PC restarts by itself, up to 5 times. It is finished when the desktop
   note says FINISHED. That note lists the results and what is left to do.

6. Sign in to TPS, plug the iO straight into the PC and open one Virtual Golf
   course. Close TPS, then double-click "3 - FINISH" in the same folder.
   Do this only when nobody is playing: the iO disconnects for a few seconds.
   Restart the PC afterward and check that TPS still sees the iO.

   If TPS cannot find the iO after that, turn IPv6 back on: press Win+R, enter
   ncpa.cpl, right-click the iO's port, Properties, tick Internet Protocol
   Version 6, OK.

This turns on File & Network Sharing for the main connection, as TrackMan's
guide asks. Keep bay PCs off any Wi-Fi or network that customers use.

Safe to run again: it skips programs already installed and settings already
correct. It does not update a TPS that is already installed.

Results are also saved in C:\Program Files\Bay-PC-Setup\report.txt
