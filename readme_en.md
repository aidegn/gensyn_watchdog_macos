# Gensyn Node Watchdog for macOS (Apple Silicon)

A watchdog script for monitoring and automatically restarting the [Gensyn rl-swarm](https://github.com/gensyn-ai/rl-swarm) node on macOS with Apple Silicon processors.

## Features

- **RAM Monitoring**: Continuously monitors system RAM usage using macOS-specific tools (`vm_stat`, `sysctl`)
- **Automatic Restart**: Automatically restarts `run_rl_swarm.sh` when RAM usage drops below a configurable threshold
- **Process Health Checks**: Monitors both `run_rl_swarm.sh` and `swarm_launcher` processes
- **Activity Detection**: Checks log files for node activity patterns to ensure the process is actually working
- **Comprehensive Logging**: Maintains detailed logs of all watchdog activities and node status
- **Optimized for Apple Silicon**: Specifically designed for ARM64 architecture with macOS memory management

## How It Works

The watchdog script monitors system RAM usage every 60 seconds (configurable). When RAM usage drops below the configured threshold (default: 50%), it indicates that the rl-swarm process may have crashed or stopped working properly. The watchdog then:

1. Checks if the node process is running
2. Verifies recent activity in log files
3. Stops the existing process if needed
4. Restarts `run_rl_swarm.sh` with proper virtual environment activation
5. Waits for a grace period to allow the node to initialize

## Installation

1. Clone this repository or download the `watchdog.sh` script:

```bash
git clone https://github.com/aidegn/gensyn_watchdog_macos.git
cd gensyn_watchdog_macos
```

2. Copy the script to your rl-swarm directory:

```bash
cp watchdog.sh /path/to/your/rl-swarm/
cd /path/to/your/rl-swarm/
chmod +x watchdog.sh
```

3. Edit the configuration variables at the top of `watchdog.sh` if needed:

```bash
NODE_NAME="gensyn"                    # Node name for logging
RAM_THRESHOLD=50                      # RAM usage threshold in percent
CHECK_INTERVAL=60                     # Check interval in seconds
GRACE_PERIOD=180                      # Grace period after restart (seconds)
ACTIVITY_CHECK_MINUTES=10             # Check for activity in last N minutes
```

## Running the Watchdog

### Using tmux (Recommended)

The watchdog should be run in a separate `tmux` or `screen` session to keep it running in the background:

```bash
# Create a new tmux session
tmux new-session -d -s watchdog

# Attach to the session
tmux attach-session -t watchdog

# Navigate to your rl-swarm directory
cd /path/to/your/rl-swarm/

# Run the watchdog
./watchdog.sh

# Detach from tmux (press Ctrl+B, then D)
```

### Using screen

```bash
# Create a new screen session
screen -S watchdog

# Navigate to your rl-swarm directory
cd /path/to/your/rl-swarm/

# Run the watchdog
./watchdog.sh

# Detach from screen (press Ctrl+A, then D)
```

### Running as a macOS Service (Optional)

If you want to run the watchdog as a macOS service that starts automatically on boot, you can create a `launchd` plist file. Here's a basic example:

1. Create a plist file at `~/Library/LaunchAgents/com.gensyn.watchdog.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.gensyn.watchdog</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>/path/to/your/rl-swarm/watchdog.sh</string>
    </array>
    <key>WorkingDirectory</key>
    <string>/path/to/your/rl-swarm</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>/path/to/your/rl-swarm/watchdog_service.log</string>
    <key>StandardErrorPath</key>
    <string>/path/to/your/rl-swarm/watchdog_service_error.log</string>
</dict>
</plist>
```

2. Load the service:

```bash
launchctl load ~/Library/LaunchAgents/com.gensyn.watchdog.plist
```

3. To unload the service:

```bash
launchctl unload ~/Library/LaunchAgents/com.gensyn.watchdog.plist
```

**Note**: Make sure to replace `/path/to/your/rl-swarm` with your actual rl-swarm directory path in the plist file.

## Configuring the RAM Threshold

The RAM threshold is a critical setting that determines when the watchdog will restart the node. Setting it correctly ensures that the watchdog only restarts when the process has actually crashed, not during normal operation.

### Recommended Setup Process

1. **Start rl-swarm manually** (without the watchdog):

```bash
cd /path/to/your/rl-swarm
source venv/bin/activate
./run_rl_swarm.sh
```

2. **Wait for the process to fully initialize** and start working (this may take several minutes).

3. **Monitor memory usage** using `top` sorted by resident memory:

```bash
top -o rsize
```

4. **Observe the memory usage** of the rl-swarm process. Look for:
   - The process name (`run_rl_swarm.sh` or `swarm_launcher`)
   - The `RSIZE` (resident memory) value
   - The overall system memory usage percentage

5. **Determine the threshold**:
   - The threshold should be set **below** the normal operating memory usage
   - For example, if rl-swarm normally uses 60-70% of system RAM when working, set the threshold to around 50-55%
   - This ensures that if the process crashes and memory drops significantly, the watchdog will restart it
   - The threshold should be low enough that it won't trigger during normal operation, but high enough to catch crashes

6. **Edit the watchdog script** and set `RAM_THRESHOLD` to your chosen value:

```bash
nano watchdog.sh
# Find the line: RAM_THRESHOLD=50
# Change to your value, e.g.: RAM_THRESHOLD=55
```

7. **Test the watchdog** by running it and monitoring the logs:

```bash
./watchdog.sh
# In another terminal, check the logs:
tail -f watchdog.log
```

### Example

If your system has 32GB RAM and rl-swarm normally uses about 20GB (62.5%) when running properly, you might set:

```bash
RAM_THRESHOLD=55  # 55% = ~17.6GB, safely below normal operation
```

This way, if the process crashes and memory drops to, say, 40% (12.8GB), the watchdog will detect it and restart the node.

## Log Files

The watchdog creates several log files in the same directory:

- **`watchdog.log`**: Main watchdog activity log with timestamps
- **`runtime.log`**: Detailed runtime information including process start/stop events and exit codes
- **`run_rl_swarm.log`**: Output from the rl-swarm node process (created by the watchdog)

Monitor these logs to understand what the watchdog is doing:

```bash
# Watch the main log in real-time
tail -f watchdog.log

# Check recent runtime events
tail -20 runtime.log

# Monitor node output
tail -f run_rl_swarm.log
```

## Requirements

- macOS with Apple Silicon (ARM64) - tested on M1, M2, M3, M4
- Bash shell
- `vm_stat` and `sysctl` commands (built into macOS)
- Gensyn rl-swarm project installed and configured
- Virtual environment with rl-swarm dependencies (optional but recommended)

## Troubleshooting

### Watchdog keeps restarting the node

- Check if `RAM_THRESHOLD` is set too high - it might be triggering during normal operation
- Verify that the node is actually starting correctly by checking `run_rl_swarm.log`
- Check system memory usage with `top -o rsize` to see actual values

### Watchdog doesn't detect crashed process

- Check if `RAM_THRESHOLD` is set too low - crashed processes might not drop below the threshold
- Verify that the process is actually using significant memory when running
- Check `watchdog.log` to see what memory values are being detected

### Process not found errors

- Ensure you're running the watchdog from the rl-swarm directory
- Verify that `run_rl_swarm.sh` exists and has execute permissions
- Check that the virtual environment path is correct if using one

## Credits

Adapted from: [https://github.com/ashishki/gensyn-node-watchdog](https://github.com/ashishki/gensyn-node-watchdog)

Optimized for macOS and Apple Silicon by the community.

## License

This script is provided as-is for use with the Gensyn rl-swarm project.

---

## 📞 Contacts and Support

If you have any questions or encounter issues, you can contact the maintainer:

<div align="center">

### 🔗 Contact the Author

[![X (Twitter)](https://img.shields.io/badge/X_(Twitter)-000000?style=for-the-badge&logo=x&logoColor=white)](https://x.com/ai_dgn)
[![Discord](https://img.shields.io/badge/Discord-5865F2?style=for-the-badge&logo=discord&logoColor=white)](https://discord.com/users/ai_dgn)

**X (Twitter):** [@ai_dgn](https://x.com/ai_dgn)  
**Discord:** `ai_dgn`

</div>
