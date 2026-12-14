from authorization.admin import require_admin
from handlers import deps
from schemas import validators as v
from utils.http import make_handler


def create_doctor(req):
    require_admin(req)
    return 201, deps.catalog_service().create_doctor(v.doctor_body(req.json()))


def update_doctor(req):
    require_admin(req)
    return deps.catalog_service().update_doctor(req.path_params["doctorId"], v.doctor_body(req.json(), partial=True))


def delete_doctor(req):
    require_admin(req)
    return deps.catalog_service().deactivate_doctor(req.path_params["doctorId"])


def create_schedule(req):
    require_admin(req)
    return 201, deps.catalog_service().create_schedule(v.schedule_body(req.json()))


def update_schedule(req):
    require_admin(req)
    return deps.catalog_service().update_schedule(req.path_params["scheduleId"],
                                                  v.schedule_body(req.json(), partial=True))


handler = make_handler({
    "POST /admin/doctors": create_doctor,
    "PATCH /admin/doctors/{doctorId}": update_doctor,
    "DELETE /admin/doctors/{doctorId}": delete_doctor,
    "POST /admin/schedules": create_schedule,
    "PATCH /admin/schedules/{scheduleId}": update_schedule,
})
