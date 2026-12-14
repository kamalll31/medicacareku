from handlers import deps
from schemas import validators as v
from utils.http import make_handler


def create(req):
    data = v.ticket_body(req.json())
    key = v.idempotency_key(req.headers.get("idempotency-key"))
    view, created = deps.queue_service().create_ticket(
        data["scheduleId"], data["patientName"], data["patientPhone"], idempotency_key=key)
    return (201 if created else 200), view


def get(req):
    return deps.queue_service().get_for_patient(req.path_params["queueId"], req.headers.get("x-ticket-token"))


def cancel(req):
    return deps.queue_service().cancel_for_patient(req.path_params["queueId"], req.headers.get("x-ticket-token"))


handler = make_handler({
    "POST /queues": create,
    "GET /queues/{queueId}": get,
    "POST /queues/{queueId}/cancel": cancel,
})
