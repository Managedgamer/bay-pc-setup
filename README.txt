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

Safe to run again: it skips programs already installed and settings already
correct. It does not update a TPS that is already installed.

Results are also saved in C:\Program Files\Bay-PC-Setup\report.txt
