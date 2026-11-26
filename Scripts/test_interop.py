"""Compare SwiftFit with Garmin's Python and C decoders on pinned upstream inputs.

Run with garmin-fit-sdk==21.222.0 installed in the active Python environment.
All downloaded files, expected values and generated activities live in a temporary directory.
"""
import json
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
from urllib.request import urlopen

from garmin_fit_sdk import Decoder, Stream

ROOT = Path(__file__).resolve().parents[1]
GARMIN = "https://media.githubusercontent.com/media/garmin/fit-sdk-tools/f3b1e1e96b66b356c9feb3c185a364329acacea4/examples"
CORPUS = "https://raw.githubusercontent.com/muktihari/fit/a5fc62aa8cf7fa385b73091383967517375ebce4/testdata"
DEVICES = "https://raw.githubusercontent.com/dtcooper/python-fitparse/d88bb6997138c38d0c578aeaaf4108df0711d1f6/tests/files"
C_SDK = "https://raw.githubusercontent.com/garmin/fit-c-sdk/f4b3c93cb539d7434531bb513433cba74ca79f40/example-sdk"
FIXTURES = {
    GARMIN: ["Activity.fit"],
    CORPUS + "/from_official_sdk": [
        "ActivityDevFields.fit", "DeveloperData.fit", "HrmPluginTestActivity.fit",
        "MonitoringFile.fit", "Settings.fit", "WeightScaleMultiUser.fit", "WeightScaleSingleUser.fit",
        "WithGearChangeData.fit", "WorkoutCustomTargetValues.fit", "WorkoutIndividualSteps.fit",
        "WorkoutRepeatGreaterThanStep.fit", "WorkoutRepeatSteps.fit", "activity_developerdata.fit",
        "activity_lowbattery.fit", "activity_multisport.fit", "activity_poolswim.fit", "activity_poolswim_with_hr.fit",
    ],
    CORPUS + "/from_garmin_forums": ["triathlon_summary_first.fit", "triathlon_summary_last.fit"],
    CORPUS: ["chained_Activity_activity_poolswim.fit"],
    DEVICES: ["2019-02-17-062644-ELEMNT-297E-195-0.fit", "coros-pace-2-cycling-misaligned-fields.fit"],
}
RECORD_FIELDS = ["timestamp", "position_lat", "position_long", "heart_rate", "distance", "altitude", "enhanced_speed"]


def download(base, name, destination):
    with urlopen(f"{base}/{name}", timeout=60) as response:
        destination.write_bytes(response.read())


def reference_values(path):
    types = []
    records = []
    event_data = []

    def message(number, fields):
        types.append(number)
        if number == 21:
            event_data.append(fields.get("data"))
        if number == 20:
            records.append([fields.get(key) for key in RECORD_FIELDS])

    decoder = Decoder(Stream.from_file(str(path)))
    _, errors = decoder.read(mesg_listener=message, apply_scale_and_offset=False,
                             convert_datetimes_to_dates=False, convert_types_to_strings=False,
                             expand_sub_fields=False, expand_components=False, merge_heart_rates=False)
    if errors:
        raise ValueError(f"{path.name}: {errors}")
    return {"name": path.name, "types": types, "records": records, "eventData": event_data}


def check_compressed_export(work):
    # The C reference supports compressed timestamps, which the Python SDK does not decode.
    sdk = work / "sdk"
    sdk.mkdir()
    for name in ("examples/decode/decode.c", "fit.c", "fit.h", "fit_config.h", "fit_include.h",
                 "fit_convert.c", "fit_convert.h", "fit_crc.c", "fit_crc.h", "fit_product.c",
                 "fit_product.h", "fit_example.h", "fit_example.c"):
        download(C_SDK, name, sdk / Path(name).name)
    subprocess.run(["cc", "-DFIT_USE_STDINT_H", "-I.", "decode.c", "fit.c", "fit_convert.c",
                    "fit_crc.c", "fit_product.c", "-lm", "-o", "decode"], cwd=sdk, check=True)
    output = subprocess.check_output([sdk / "decode", work / "compressed.fit"], text=True)
    records = re.findall(r"Record: timestamp=(\d+), distance = ([\d.]+)m", output)
    expected = [(str(1_000_000_030 + i), f"{i:.3f}") for i in range(10)]
    if records != expected or "File converted successfully." not in output:
        raise ValueError(f"Garmin C decoded unexpected compressed records: {records}")


def check_activity_export(work):
    decoder = Decoder(Stream.from_file(str(work / "normal.fit")))
    messages, errors = decoder.read(convert_datetimes_to_dates=False, convert_types_to_strings=False)
    if errors:
        raise ValueError(errors)
    records = messages["record_mesgs"]
    expected = [(1_000_000_030 + i, 130 + i, i) for i in range(10)]
    if [(r["timestamp"], r["heart_rate"], r["distance"]) for r in records] != expected:
        raise ValueError("Garmin decoded unexpected record measurements")
    for name in ("session_mesgs", "lap_mesgs"):
        [summary] = messages[name]
        if (summary["start_time"], summary["timestamp"], summary["total_elapsed_time"],
                summary["total_timer_time"], summary["total_distance"]) != (1_000_000_030, 1_000_000_039, 9, 9, 9):
            raise ValueError(f"Incorrect {name}: {summary}")
    [activity] = messages["activity_mesgs"]
    if (activity["num_sessions"], activity["total_timer_time"], activity["local_timestamp"]) != (1, 9, 1_000_003_639):
        raise ValueError(f"Incorrect activity summary: {activity}")


def main():
    with TemporaryDirectory() as directory:
        work = Path(directory)
        expected = []
        for base, names in FIXTURES.items():
            for name in names:
                download(base, name, work / name)
                expected.append(reference_values(work / name))
        (work / "expected.json").write_text(json.dumps(expected))
        # Garmin's Python SDK cannot read this fixture's compressed timestamp headers.
        for name in ("compressed-speed-distance.fit", "compressed-speed-distance-records.csv"):
            download(DEVICES, name, work / name)
        # This published Strava sample is 19 bytes shorter than its declared file size.
        download(DEVICES, "strava-android-app-201.10-b1218918.fit", work / "truncated.fit")
        subprocess.run(["swift", "test", "--filter", "GarminInteropTests"], cwd=ROOT, check=True,
                       env={**os.environ, "SWIFTFIT_INTEROP_DIR": str(work)})
        check_activity_export(work)
        check_compressed_export(work)
        print(f"Compared {len(expected)} input files with Garmin's Python SDK and the compressed export with its C SDK.")


if __name__ == "__main__":
    main()
