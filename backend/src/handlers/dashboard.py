from authorization.admin import require_admin
from handlers import deps
from schemas import validators as v
from utils.http import make_handler
from utils.timeutil import wib_date


def summary(req):
    require_admin(req)
    date = v.date_str(req.query["date"]) if req.query.get("date") else wib_date(deps.queue_service().clock())
    return deps.dashboard_service().summary(date)


handler = make_handler({"GET /admin/dashboard": summary})
