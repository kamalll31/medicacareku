from handlers import deps
from utils.http import make_handler


def health(req):
    # Tanpa akses database: dipakai untuk baseline latency jaringan (bagian 18.8).
    return {"status": "ok"}


def list_doctors(req):
    return {"items": deps.catalog_service().list_doctors(req.query.get("category"))}


def get_doctor(req):
    return deps.catalog_service().get_doctor(req.path_params["doctorId"])


def list_schedules(req):
    from schemas.validators import date_str
    date = date_str(req.query["date"]) if req.query.get("date") else None
    return {"items": deps.catalog_service().list_schedules(date=date, doctor_id=req.query.get("doctorId"))}


def progress(req):
    return deps.queue_service().progress(req.path_params["scheduleId"])


handler = make_handler({
    "GET /health": health,
    "GET /doctors": list_doctors,
    "GET /doctors/{doctorId}": get_doctor,
    "GET /schedules": list_schedules,
    "GET /schedules/{scheduleId}/progress": progress,
})
