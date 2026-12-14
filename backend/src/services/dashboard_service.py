from collections import Counter

from repositories.keys import STATUSES


class DashboardService:
    def __init__(self, repo):
        self.repo = repo

    def summary(self, date):
        tickets = self.repo.list_by_date(date)
        by_status = Counter(t["status"] for t in tickets)
        by_doctor = Counter(t["doctorId"] for t in tickets)
        names = {}
        for did in by_doctor:
            d = self.repo.get_doctor(did)
            names[did] = d["name"] if d else did
        return {
            "date": date,
            "totalIssued": len(tickets),
            # pasien datang = tiket yang pernah check-in (satu timestamp, tanpa hitung ganda)
            "totalCheckedIn": sum(1 for t in tickets if t.get("checkedInAt")),
            "byStatus": {s: by_status.get(s, 0) for s in STATUSES},
            "byDoctor": [{"doctorId": k, "doctorName": names[k], "count": v} for k, v in by_doctor.most_common()],
        }
