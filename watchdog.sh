#!/bin/bash

# ===================================================================
# Gensyn Node Watchdog for Apple Silicon - RAM Monitoring
# ===================================================================
# 
# Functionality:
# - Monitor RAM usage
# - Automatically restart ./run_rl_swarm.sh when RAM drops below 50%
# - Optimized for Apple Silicon (ARM64)
#
# Adapted from: https://github.com/ashishki/gensyn-node-watchdog
# ===================================================================

# === CONFIGURATION ===
NODE_NAME="gensyn"
NODE_DIR="$(pwd)"                                     # Current directory
LOG_FILE="$NODE_DIR/watchdog.log"
RUNTIME_LOG="$NODE_DIR/runtime.log"             # Runtime log file for exit codes
NODE_OUTPUT_LOG="$NODE_DIR/run_rl_swarm.log"         # Node output log to monitor
LAUNCH_CMD="./run_rl_swarm.sh"                        # Launch command
CHECK_INTERVAL=60                                     # Check interval in seconds (1 minute)
RAM_THRESHOLD=50                                      # RAM usage threshold in percent
GRACE_PERIOD=180                                       # Grace period after restart
VENV_PATH="$NODE_DIR/venv"                   # Virtual environment path
ACTIVITY_CHECK_MINUTES=10                             # Check for activity in last N minutes

# === LOGGING FUNCTION ===
log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

# === VALIDATE NUMERIC VALUE ===
validate_numeric() {
    local value="$1"
    local default="${2:-0}"
    
    # Remove any non-digits and check if it's a valid number
    if [[ "$value" =~ ^[0-9]+$ ]]; then
        echo "$value"
    else
        echo "$default"
    fi
}

# === GET RAM USAGE FOR macOS ===
get_memory_usage() {
    # Get memory statistics via vm_stat
    local vm_stat_output=$(vm_stat)
    
    if [ -z "$vm_stat_output" ]; then
        log "ERROR: vm_stat returned empty output"
        return 1
    fi
    
    # Extract the number of all types of pages with better parsing
    local pages_active_raw=$(echo "$vm_stat_output" | grep "Pages active:" | awk '{print $3}' | tr -d '.')
    local pages_wired_raw=$(echo "$vm_stat_output" | grep "Pages wired down:" | awk '{print $4}' | tr -d '.')
    local pages_inactive_raw=$(echo "$vm_stat_output" | grep "Pages inactive:" | awk '{print $3}' | tr -d '.')
    local pages_free_raw=$(echo "$vm_stat_output" | grep "Pages free:" | awk '{print $3}' | tr -d '.')
    local pages_speculative_raw=$(echo "$vm_stat_output" | grep "Pages speculative:" | awk '{print $3}' | tr -d '.')
    local pages_compressed_raw=$(echo "$vm_stat_output" | grep "Pages occupied by compressor:" | awk '{print $5}' | tr -d '.')
    
    # Validate and set defaults for all values
    local pages_active=$(validate_numeric "$pages_active_raw" 0)
    local pages_wired=$(validate_numeric "$pages_wired_raw" 0)
    local pages_inactive=$(validate_numeric "$pages_inactive_raw" 0)
    local pages_free=$(validate_numeric "$pages_free_raw" 0)
    local pages_speculative=$(validate_numeric "$pages_speculative_raw" 0)
    local pages_compressed=$(validate_numeric "$pages_compressed_raw" 0)
    
    # Get page size (usually 4KB on macOS)
    local page_size=$(pagesize)
    if [ -z "$page_size" ] || ! [[ "$page_size" =~ ^[0-9]+$ ]]; then
        log "ERROR: Invalid page size: $page_size"
        return 1
    fi
    
    # Calculate total memory
    local total_memory=$(sysctl -n hw.memsize)
    if [ -z "$total_memory" ] || ! [[ "$total_memory" =~ ^[0-9]+$ ]]; then
        log "ERROR: Invalid total memory: $total_memory"
        return 1
    fi
    
    # Calculate used memory (everything except free and speculative)
    # Active + Wired + Inactive + Compressed = actually used memory
    local used_pages=$((pages_active + pages_wired + pages_inactive + pages_compressed))
    local used_memory=$((used_pages * page_size))
    
    # Calculate usage percentage
    local memory_usage_percent=$((used_memory * 100 / total_memory))
    
    # Debug info will be logged by the calling function
    
    echo "$memory_usage_percent"
}

# === ALTERNATIVE MEMORY USAGE METHOD (via ps and top) ===
get_memory_usage_alternative() {
    # Method via ps for cross-validation
    local ps_memory=$(ps -caxm -orss,comm 2>/dev/null | awk '{ sum += $1 } END { print int(sum/1024) }')
    local total_memory=$(sysctl -n hw.memsize 2>/dev/null)
    
    # Validate values
    ps_memory=$(validate_numeric "$ps_memory" 0)
    total_memory=$(validate_numeric "$total_memory" 0)
    
    if [ "$total_memory" -eq 0 ]; then
        log "ERROR: Could not get total memory for alternative method"
        return 1
    fi
    
    local total_memory_mb=$((total_memory / 1024 / 1024))
    local ps_usage_percent=$((ps_memory * 100 / total_memory_mb))
    
    echo "$ps_usage_percent"
}

# Comprehensive memory check removed - using simple vm_stat with ps fallback

# === SYSTEM STATUS CHECK ===
log_system_status() {
    log "=== SYSTEM STATUS ==="
    
    # Show running processes (similar to ps aux)
    log "Top memory consuming processes:"
    ps aux | head -1 > /tmp/ps_header.txt
    ps aux | sort -nr -k4 | head -10 > /tmp/ps_body.txt
    cat /tmp/ps_header.txt /tmp/ps_body.txt | while read line; do
        log "  $line"
    done
    rm -f /tmp/ps_header.txt /tmp/ps_body.txt
    
    # Show memory usage
    log "Memory usage by vm_stat:"
    vm_stat | while read line; do
        log "  $line"
    done
    
    log "========================"
}

# === CHECK IF run_rl_swarm.sh PROCESS IS RUNNING ===
is_node_running() {
    # Check if run_rl_swarm.sh or swarm_launcher process is running
    if pgrep -f "run_rl_swarm.sh" > /dev/null || pgrep -f "swarm_launcher" > /dev/null; then
        return 0  # Process is running
    else
        return 1  # Process is not running
    fi
}

# === VIRTUAL ENVIRONMENT ACTIVATION ===
activate_venv() {
    if [ -d "$VENV_PATH" ] && [ -f "$VENV_PATH/bin/activate" ]; then
        log "Activating virtual environment at $VENV_PATH"
        export VIRTUAL_ENV="$VENV_PATH"
        export PATH="$VENV_PATH/bin:$PATH"
        return 0
    else
        log "Virtual environment not found, continuing without it"
        return 1
    fi
}

# === RUNTIME LOGGING FUNCTIONS ===
runtime_log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$RUNTIME_LOG"
}

log_process_start() {
    runtime_log "RL Swarm node starting via watchdog..."
    runtime_log "Command: $LAUNCH_CMD"
    runtime_log "Working directory: $NODE_DIR"
}

log_process_stop() {
    local exit_code=${1:-"unknown"}
    runtime_log "RL Swarm node stopped"
    runtime_log "[WATCHDOG_EXIT_CODE] $exit_code"
}

# === GET PROCESS PID ===
get_node_pid() {
    # First try to get swarm_launcher PID (the actual worker process)
    local pid=$(pgrep -f "swarm_launcher" | head -1)
    if [ ! -z "$pid" ]; then
        echo "$pid"
        return 0
    fi
    # Fallback to run_rl_swarm.sh if swarm_launcher not found
    pgrep -f "run_rl_swarm.sh" | head -1
}

# === CHECK NODE ACTIVITY FROM LOGS ===
check_node_activity() {
    if [ ! -f "$NODE_OUTPUT_LOG" ]; then
        log "WARNING: Node output log not found: $NODE_OUTPUT_LOG"
        return 1
    fi
    
    # Check for recent activity in the last ACTIVITY_CHECK_MINUTES
    local activity_patterns=(
        "Already finished round"
        "Joining round"
        "Starting round"
        "Map: 100%"
        "genrl.logging_utils.global_defs"
    )
    
    local recent_activity=false
    local activity_details=""
    
    # Look for activity in the last N minutes
    for pattern in "${activity_patterns[@]}"; do
        # Find recent log entries (within last ACTIVITY_CHECK_MINUTES)
        local recent_logs=$(tail -100 "$NODE_OUTPUT_LOG" 2>/dev/null | grep "$pattern" | tail -3)
        
        if [ ! -z "$recent_logs" ]; then
            recent_activity=true
            # Extract the latest activity
            local latest_activity=$(echo "$recent_logs" | tail -1)
            activity_details="$activity_details\n  $latest_activity"
            
            # Log to runtime log
            runtime_log "Node activity detected: $latest_activity"
        fi
    done
    
    if [ "$recent_activity" = true ]; then
        runtime_log "Node is active - recent activity found"
        log "Node activity detected in logs"
        return 0
    else
        runtime_log "No recent node activity detected"
        log "No recent node activity in logs"
        return 1
    fi
}

# === GET LATEST ROUND INFO ===
get_latest_round_info() {
    if [ ! -f "$NODE_OUTPUT_LOG" ]; then
        return 1
    fi
    
    # Extract latest round number
    local latest_round=$(tail -50 "$NODE_OUTPUT_LOG" 2>/dev/null | grep -E "(Starting round:|Already finished round:|Joining round)" | tail -1 | grep -o "round: [0-9]*" | awk '{print $2}')
    
    if [ ! -z "$latest_round" ]; then
        runtime_log "Latest round: $latest_round"
        echo "$latest_round"
        return 0
    fi
    
    return 1
}

# === ENHANCED PROCESS MONITORING ===
is_node_healthy() {
    # Check if process is running
    if ! is_node_running; then
        log "Node process not running"
        return 1
    fi
    
    # Check log activity (optional - don't fail if logs are not available)
    if check_node_activity; then
        # Get latest round info for runtime log
        get_latest_round_info >/dev/null
        return 0
    else
        log "WARNING: Process running but no recent log activity"
        # Don't fail on log activity check - process might be in different state
        return 0
    fi
}

# === MONITOR PROCESS EXIT CODE ===
check_process_exit_code() {
    local pid=$(get_node_pid)
    if [ ! -z "$pid" ]; then
        # ??????????????????, ?????? ???? ??????????????
        if ! kill -0 "$pid" 2>/dev/null; then
            # Process has exited, try to get exit code
            wait "$pid" 2>/dev/null
            local exit_code=$?
            log_process_stop "$exit_code"
            log "Process $pid exited with code: $exit_code"
            return 1
        fi
    fi
    return 0
}

# === NODE RESTART ===
restart_node() {
    local restart_reason=${1:-"unknown"}
    log "Restarting node $NODE_NAME (reason: $restart_reason)..."

    # Get process PID for monitoring
    local current_pid=$(get_node_pid)
    if [ ! -z "$current_pid" ]; then
        log "Stopping process with PID: $current_pid"
    fi

    # Stop all processes related to run_rl_swarm.sh
    pkill -f "run_rl_swarm.sh" 2>/dev/null
    pkill -f "swarm_launcher" 2>/dev/null
    
    # Log the stop
    if [ ! -z "$current_pid" ]; then
        log_process_stop "SIGTERM"
    fi
    
    # Wait for processes to finish
    sleep 2

    # Check that we are in the correct directory and the file exists
    if [ ! -f "$LAUNCH_CMD" ]; then
        log "ERROR: File $LAUNCH_CMD not found in directory $NODE_DIR"
        log "Current directory: $(pwd)"
        log "Directory contents:"
        ls -la
        return 1
    fi

    # Activate virtual environment
    activate_venv
    
    # Start new process in background
    cd "$NODE_DIR"
    log_process_start
    nohup bash "$LAUNCH_CMD" > "$NODE_DIR/run_rl_swarm.log" 2>&1 &
    
    # Get new PID
    sleep 1
    local new_pid=$(get_node_pid)
    if [ ! -z "$new_pid" ]; then
        log "Node $NODE_NAME restarted with PID: $new_pid"
        runtime_log "New process PID: $new_pid"
    else
        log "WARNING: Could not determine new process PID"
    fi
    
    log "Waiting $GRACE_PERIOD seconds for node initialization..."
    sleep $GRACE_PERIOD
}

# === CHECK DEPENDENCIES ===
check_dependencies() {
    log "Checking dependencies for Apple Silicon..."
    
    # Check architecture
    local arch=$(uname -m)
    if [ "$arch" != "arm64" ]; then
        log "WARNING: Script optimized for Apple Silicon (arm64), current architecture: $arch"
    else
        log "Apple Silicon (arm64) architecture confirmed"
    fi
    
    # Check for required commands
    if ! command -v vm_stat &> /dev/null; then
        log "ERROR: vm_stat command not found"
        exit 1
    fi
    
    if ! command -v sysctl &> /dev/null; then
        log "ERROR: sysctl command not found"
        exit 1
    fi
    
    # Check virtual environment
    if [ -d "$VENV_PATH" ] && [ -f "$VENV_PATH/bin/activate" ]; then
        log "Virtual environment found at $VENV_PATH"
    else
        log "WARNING: Virtual environment not found at $VENV_PATH"
        log "The script will try to run without virtual environment"
    fi
    
    log "All dependencies checked"
}

# === SIGNAL HANDLERS ===
cleanup() {
    log "Termination signal received. Stopping watchdog..."
    exit 0
}

# Set up signal handlers
trap cleanup SIGINT SIGTERM

# === STARTUP MESSAGE ===
log "=== Gensyn Node Watchdog for Apple Silicon started ==="
log "Node: $NODE_NAME"
log "Directory: $NODE_DIR" 
log "Watchdog log: $LOG_FILE"
log "Runtime log: $RUNTIME_LOG"
log "Node output log: $NODE_OUTPUT_LOG"
log "RAM threshold: ${RAM_THRESHOLD}%"
log "Check interval: ${CHECK_INTERVAL} seconds"
log "Activity check: ${ACTIVITY_CHECK_MINUTES} minutes"
log "Launch command: $LAUNCH_CMD"
log "Virtual environment: $VENV_PATH"

# Check dependencies
check_dependencies

# Initialize runtime log
runtime_log "=== Watchdog session started ==="
runtime_log "Watchdog PID: $$"

# === MAIN MONITORING LOOP ===
while true; do
    # Get current memory usage using primary vm_stat method
    memory_usage=$(get_memory_usage 2>/dev/null)
    
    if [ -z "$memory_usage" ] || ! [[ "$memory_usage" =~ ^[0-9]+$ ]]; then
        log "WARNING: vm_stat method failed, trying ps method..."
        
        # Fallback to ps method
        memory_usage=$(get_memory_usage_alternative 2>/dev/null)
        if [ ! -z "$memory_usage" ] && [[ "$memory_usage" =~ ^[0-9]+$ ]]; then
            log "SUCCESS: Using ps method: ${memory_usage}%"
        else
            log "ERROR: All memory detection methods failed"
            sleep $CHECK_INTERVAL
            continue
        fi
    fi
    
    log "Final RAM usage: ${memory_usage}%"
    
    # Check process exit code
    if ! check_process_exit_code; then
        log "Process exited unexpectedly. Restarting..."
        restart_node "process_exited"
    # Check if memory usage is below threshold
    elif [ "$memory_usage" -lt "$RAM_THRESHOLD" ]; then
        log "RAM usage (${memory_usage}%) is below threshold (${RAM_THRESHOLD}%)"
        
        # Check if node is running and healthy
        if is_node_healthy; then
            log "Node is running but RAM is low. Restarting..."
            log_system_status
            restart_node "low_ram_usage"
        else
            log "Node is not running or unhealthy and RAM is low. Starting..."
            log_system_status
            restart_node "node_not_running_low_ram"
        fi
    else
        log "RAM usage is normal (${memory_usage}% >= ${RAM_THRESHOLD}%)"
        
        # Check if node is running and healthy
        if ! is_node_healthy; then
            log "Node is not running or unhealthy but RAM is normal. Starting..."
            restart_node "node_not_running_or_unhealthy"
        else
            # Log process activity to runtime log with detailed info
            current_pid=$(get_node_pid)
            if [ ! -z "$current_pid" ]; then
                # Get latest round info if available
                latest_round=$(get_latest_round_info 2>/dev/null)
                if [ ! -z "$latest_round" ]; then
                    runtime_log "RL Swarm process is healthy (PID: $current_pid, Round: $latest_round)"
                else
                    runtime_log "RL Swarm process is active (PID: $current_pid)"
                fi
            fi
        fi
    fi
    
    # Wait before next check
    sleep $CHECK_INTERVAL
done
