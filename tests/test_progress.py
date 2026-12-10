from fretshelf.media import Converter, progress


def test_percentage_and_time_left():
    assert progress("out_time_us=30000000\n", duration=120, elapsed=10) == {"progress": 0.25, "eta": 30}


def test_no_estimate_at_the_start():
    assert progress("out_time_us=1000000", duration=100, elapsed=1)["eta"] is None


def test_other_lines_and_unknown_length_are_ignored():
    assert progress("frame=12", duration=100, elapsed=10) is None
    assert progress("out_time_us=N/A", duration=100, elapsed=10) is None
    assert progress("out_time_us=5000000", duration=0, elapsed=10) is None


def test_emptied_cache_means_convert_again(tmp_path):
    converter = Converter(tmp_path)
    converter._set("abc", state="ready")
    assert converter.status("abc") == {"state": "needed"}
