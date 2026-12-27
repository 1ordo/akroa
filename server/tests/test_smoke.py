# SPDX-License-Identifier: LicenseRef-Akroa
from conftest import AUTH


def test_one_recording_goes_all_the_way(server):
    cid = server.upload()
    assert server.status(cid) == "queued"
    assert server.work() == 1
    body = server.get(cid).json()
    assert body == {"client_id": cid, "status": "done", "reason": None, "mode": "work", "title": "Test meeting", "error": None}
    assert server.count("segments") == 1 and server.count("points") == 1
