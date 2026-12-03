#!/bin/bash

# Install WPE WebKit for Zero 2W

# Step 1: Install WPE WebKit
sudo apt update
sudo apt install -y wpewebkit-driver cog

# Step 2: Set Up the Kiosk Script
cat << 'EOF' > ~/kiosk.sh
#!/bin/bash
# Required for hardware acceleration on Pi
export WPE_BCM_FB_TOUCH=1
# Run Cog (WPE) in fullscreen
# --platform=drm runs it directly on the display without needing a desktop
cog --platform=drm https://minaros.com/device
EOF

chmod +x ~/kiosk.sh

# Step 3: Run at Boot (The Clean Way)
sudo tee /etc/systemd/system/kiosk.service > /dev/null << 'EOF'
[Unit]
Description=WPE Kiosk
After=network-online.target
[Service]
User=pi
ExecStart=/home/pi/kiosk.sh
Restart=always
[Install]
WantedBy=multi-user.target
EOF

sudo systemctl enable kiosk.service
sudo systemctl start kiosk.service
