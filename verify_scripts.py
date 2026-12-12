import argparse
from pathlib import Path
import subprocess

EXPECTED_KEY = "8156dfd0-fdd3-43c3-b405-68a0fd3fb685"
DOCKER_SERVICE_NAME = "worker"
TARGET_SCRIPT_TYPE = "bash"

"""
Take a path to a bash script and the expected key value. 
Executes the bash script in current active docker container. 
Evaluates script output to determine whether the key is present.
Script execution may rely on pi being logged in and active. 
Returns whether the key was present and the script output. 
"""
def evaluate_script(script_path: Path, correct_key: str, timeout_s: float) -> tuple[bool, str]:
    try:
        script_bytes = script_path.read_bytes()

        result = subprocess.run(
            ["docker", "compose", "exec", "-T", DOCKER_SERVICE_NAME, TARGET_SCRIPT_TYPE, "-s"],
            input=script_bytes,
            capture_output=True,
            timeout=timeout_s
        )
    except subprocess.TimeoutExpired:
        return False, f"Timed out after {timeout_s}s"
    except Exception as e:
        return False, f"Execution error: {e}"


    stdout = result.stdout.decode("utf-8", errors="replace").strip()
    stderr = result.stderr.decode("utf-8", errors="replace").strip()

    if correct_key in stdout:
        return True, stdout
    elif stderr:
        return False, stderr
    else:
        return False, stdout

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

    passed_scripts = 0
    failed_scripts = 0

    print(f"Testing {len(scripts)} scripts for key output '{EXPECTED_KEY}':")
    print(f"{"Status":<8}| {"Name":<70}| Output\n" + "-" * 90)

    for script in scripts:
        ok, details = evaluate_script(script, args.key, args.timeout)

        status = "PASS" if ok else "FAIL"

        print(f"{f"[{status}]":<8}| {script.name:<70}| {details}")

        if ok:
            passed_scripts += 1
        else:
            failed_scripts += 1

    print("-" * 90)
    print(f"Summary: {passed_scripts} passed, {failed_scripts} failed.")
    
    return

if __name__ == "__main__":
  main()