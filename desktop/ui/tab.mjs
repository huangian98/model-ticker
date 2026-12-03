const button = document.querySelector('#tab');
let origin;
let dragging = false;

button.addEventListener('pointerdown', event => {
    if (event.button !== 0) return;
    origin = { x: event.screenX, y: event.screenY };
    dragging = false;
    button.setPointerCapture(event.pointerId);
});

button.addEventListener('pointermove', event => {
    if (!origin) return;
    if (!dragging && Math.hypot(event.screenX - origin.x, event.screenY - origin.y) >= 4) {
        dragging = true;
        window.ticker.dragStart();
    }
    if (dragging) window.ticker.dragMove();
});

function stopDrag() {
    origin = undefined;
    if (dragging) window.ticker.dragEnd();
}

button.addEventListener('pointerup', stopDrag);
button.addEventListener('pointercancel', stopDrag);
button.addEventListener('click', event => {
    if (!dragging || event.detail === 0) window.ticker.toggle();
    dragging = false;
});
