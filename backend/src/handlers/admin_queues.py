from authorization.admin import require_admin
from handlers import deps
from schemas import validators as v
from utils.http import make_handler
from utils.timeutil import wib_date


def list_queues(req):
    require_admin(req)
    svc = deps.queue_service()
    date = v.date_str(req.query["date"]) if req.query.get("date") else wib_date(svc.clock())
    status = req.query.get("status")
    sid = v.clean_text(req.query["scheduleId"], "scheduleId", 3, 64) if req.query.get("scheduleId") else None
    return {"date": date, "items": svc.list_for_admin(date, req.query.get("doctorId"), status, sid)}


def walk_in(req):
    actor = require_admin(req)
    data = v.walkin_body(req.json())
    view, _ = deps.queue_service().create_ticket(
        data["scheduleId"], data["patientName"], data["patientPhone"], source="WALKIN", actor=actor)
    return 201, view


def call_next(req):
    actor = require_admin(req)
    return deps.queue_service().call_next(req.path_params["scheduleId"], actor)


def _action(name):
    def fn(req):
        actor = require_admin(req)
        return deps.queue_service().admin_action(req.path_params["queueId"], name, actor)
    return fn


routes = {
    "GET /admin/queues": list_queues,
    "POST /admin/queues/walk-in": walk_in,
    "POST /admin/schedules/{scheduleId}/call-next": call_next,
}
for _name in ("check-in", "call", "start", "skip", "complete", "cancel"):
    routes[f"POST /admin/queues/{{queueId}}/{_name}"] = _action(_name)

handler = make_handler(routes)
