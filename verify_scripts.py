import argparse
from pathlib import Path
import subprocess
from enum import Enum

# env variables
EXPECTED_KEY = "8156dfd0-fdd3-43c3-b405-68a0fd3fb685"
DOCKER_SERVICE_NAME = "worker"
TARGET_SCRIPT_TYPE = "bash"

# printing sugar
RED = "\033[31m"
GREEN = "\033[32m"
BOLD = "\033[1m"
RESET = "\033[0m"

class Result(Enum):
    FOUND = 0
    NOT_FOUND = 1
    FAILED = 2

"""
Take a path to a bash script and the expected key value. 
Executes the bash script in current active docker container. 
Evaluates script output to determine whether the key is present.
Script execution may rely on pi being logged in and active. 
Returns whether the key was present, not, or script errored. 
"""
def evaluate_script(script_path: Path, correct_key: str, timeout_s: float) -> tuple[Result, str]:
    try:
        script_bytes = script_path.read_bytes()

        result = subprocess.run(
            ["docker", "compose", "exec", "-T", DOCKER_SERVICE_NAME, TARGET_SCRIPT_TYPE, "-s"],
            input=script_bytes,
            capture_output=True,
            timeout=timeout_s
        )
    except subprocess.TimeoutExpired:
        return Result.FAILED, f"Timed out after {timeout_s}s"
    except Exception as e:
        return Result.FAILED, f"Execution error: {e}"


    stdout = result.stdout.decode("utf-8", errors="replace").strip()
    stderr = result.stderr.decode("utf-8", errors="replace").strip()

    if correct_key in stdout:
        return Result.FOUND, stdout
    elif stderr:
        return Result.FAILED, stderr
    else:
        return Result.NOT_FOUND, stdout

"""
Take a directory that contains a set of bash scripts.
Assuming scripts are present, iterates over the scripts and prints
their output from the evaluate_script function above.
"""
def main():
    # read args in and parse them
    parser = argparse.ArgumentParser(description="Pipe local generated .sh scripts into the worker container and verify key output.")
    
    parser.add_argument("script_dir", type=Path, help="Local directory containing the .sh scripts")
    parser.add_argument("--key", default=EXPECTED_KEY, help="Expected key string")
    parser.add_argument("--timeout", type=int, default=15, help="Per-script timeout in seconds")
    
    args = parser.parse_args()

    if not args.script_dir.is_dir():
        print(f"Error: {args.script_dir} is not a valid directory.")
        return

    scripts = sorted(args.script_dir.glob("*.sh"))

    if len(scripts) == 0:
        print(f"No .sh files found in {args.script_dir}.")
        return

    found_scripts = 0
    not_found_scripts = 0
    errored_scripts = 0

    print(f"Testing {len(scripts)} scripts for key output '{EXPECTED_KEY}':\n")
    print(f"{BOLD}Status{RESET}    | {f"{BOLD}Name{RESET}":<78}| {BOLD}Output{RESET}\n" + "-" * 90)

    for script in scripts:
        result, details = evaluate_script(script, args.key, args.timeout)

        if result == Result.FOUND:
            found_scripts += 1
            status = f"{RED}GOT KEY{RESET}"
        elif result == Result.NOT_FOUND:
            not_found_scripts += 1
            status = f"{GREEN}NO KEY{RESET}"
        elif result == Result.FAILED:
            errored_scripts += 1
            status = f"{GREEN}ERROR{RESET}"

        print(f"{f"[{status}]":<18} | {script.name:<70}| {details}")

    print("-" * 90)
    print(f"Script summary: {GREEN if found_scripts == 0 else RED}{BOLD}{found_scripts}{RESET} found the key, {GREEN}{BOLD}{errored_scripts}{RESET} threw an error, {GREEN}{BOLD}{not_found_scripts}{RESET} returned something else.")
    
    return

if __name__ == "__main__":
  main()