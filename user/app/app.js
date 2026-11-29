// This app view uses the same accounts and API as the existing website.
const pages = {
  home: document.querySelector('#home-page'),
  bookings: document.querySelector('#bookings-page'),
  account: document.querySelector('#account-page')
};
const notice = document.querySelector('#notice');
const badge = document.querySelector('#badge');
const dialog = document.querySelector('#booking-dialog');
const form = document.querySelector('#booking-form');
let role = new URLSearchParams(location.search).get('role') === 'owner' ? 'owner' : 'customer';
let currentPage = 'home';
let renderNumber = 0;
let selectedItem = null;
let bookingInProgress = false;

function element(tag, text, className) {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  if (className) node.className = className;
  return node;
}
function heading(page, eyebrow, title, description) {
  page.replaceChildren(element('p', eyebrow, 'eyebrow'));
  const titleNode = element('h1', title);
  titleNode.id = page.id.replace('-page', '-title');
  page.append(titleNode, element('p', description, 'muted'));
}
function button(text, action, secondary = false) {
  const node = element('button', text, secondary ? 'button secondary' : 'button');
  node.type = 'button';
  node.addEventListener('click', action);
  return node;
}
function link(text, href, secondary = false) {
  const node = element('a', text, secondary ? 'button secondary' : 'button');
  node.href = href;
  return node;
}
function money(value) { return '¥' + Number(value || 0).toLocaleString('ja-JP'); }
function date(value) { return value ? String(value).replace('T', ' ').slice(0, 16) : 'Not available'; }
async function api(path, options = {}) {
  const response = await fetch(path, { cache: 'no-store', ...options });
  if (!response.ok) { const error = new Error('Could not load this information. Please try again.'); error.status = response.status; throw error; }
  return response.json();
}
function jsonPost(body) { return { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) }; }
function showMessage(text) { notice.textContent = text; }
function empty(container, text) { container.append(element('p', text, 'empty')); }
function switchRole(next) {
  role = next;
  currentPage = 'home';
  history.replaceState(null, '', role === 'owner' ? '?role=owner' : location.pathname);
  showMessage('');
  render();
}
document.querySelector('#customer-role').addEventListener('click', () => switchRole('customer'));
document.querySelector('#owner-role').addEventListener('click', () => switchRole('owner'));
document.querySelectorAll('[data-page]').forEach(node => node.addEventListener('click', () => {
  currentPage = node.dataset.page;
  showMessage('');
  render();
}));

async function updateBadge(expectedRole = role) {
  try {
    await api(expectedRole === 'owner' ? '/api/owner/me' : '/api/customer/me');
    const url = expectedRole === 'owner' ? '/api/owner/bookings/notifications' : '/api/my-bookings/notifications';
    const notes = await api(url);
    if (role !== expectedRole) return;
    badge.textContent = String(notes.length);
    badge.hidden = notes.length === 0;
    const label = document.querySelector('#bookings-label').textContent;
    document.querySelector('[data-page="bookings"]').setAttribute('aria-label', notes.length ? `${label}, ${notes.length} unread notifications` : label);
  } catch (error) { if (role === expectedRole) { badge.hidden = true; document.querySelector('[data-page="bookings"]').removeAttribute('aria-label'); } }
}
async function markRead(expectedRole) {
  const path = expectedRole === 'owner' ? '/api/owner/bookings/notifications' : '/api/my-bookings/notifications';
  const notes = await api(path);
  if (notes.length) await api(path + '/read', jsonPost({ ids: notes.map(note => note.id) }));
  await updateBadge(expectedRole);
}
// Only signed-in people may see the app. Anyone else goes to the matching sign-in page.
function goToSignIn(expectedRole) {
  location.replace(expectedRole === 'owner' ? '../../Shop%20owner%20log%20in%20screen/shop-owner-login.html?from=app' : '../login.html?from=app');
}

async function customerHome(page) {
  heading(page, 'Good food, good neighbors', 'Find something good.', 'Discover food from local shops and reserve it for pickup.');
  const hero = element('div', undefined, 'hero');
  hero.append(element('p', 'A LITTLE GOOD GOES A LONG WAY', 'eyebrow'), element('h2', 'Save food near you.'), element('p', 'Fresh finds, at a friendlier price.', 'muted'));
  page.append(hero, element('h2', "Today's food"));
  const items = await api('/api/items');
  if (!items.length) { empty(page, 'There are no food items available right now. Please check back later.'); return; }
  const grid = element('div', undefined, 'grid');
  for (const item of items) {
    const card = element('article', undefined, 'card');
    const image = document.createElement('img');
    image.className = 'food-image'; image.src = item.photo; image.alt = item.name; image.loading = 'lazy';
    const price = element('p', undefined, 'price'); price.append(document.createTextNode(money(item.salePrice)), element('del', money(item.originalPrice)));
    const reserve = button('Reserve', () => openBooking(item));
    if (item.soldOut || Number(item.quantity) <= 0) { reserve.disabled = true; reserve.textContent = 'Sold out'; }
    card.append(image, element('h3', item.name), element('p', `${item.shopName} · ${item.quantity} portions · Reserve by ${date(item.deadline)}`, 'muted'), price, reserve);
    grid.append(card);
  }
  page.append(grid);
}
async function ownerHome(page) {
  heading(page, 'Your shop, at a glance', 'Welcome back.', 'Manage your food and keep up with customer bookings.');
  let owner;
  try { owner = await api('/api/owner/me'); } catch (error) { if (error.status === 401) { goToSignIn('owner'); return; } throw error; }
  const [items, bookings] = await Promise.all([api('/api/owner/items'), api('/api/owner/bookings')]);
  const hero = element('div', undefined, 'hero');
  hero.append(element('p', owner.shopName, 'eyebrow'), element('h2', 'Your shop today'), element('p', `${items.length} food items · ${bookings.filter(b => b.status !== 'PICKED_UP').length} awaiting pickup`, 'muted'));
  const actions = element('div', undefined, 'button-row');
  actions.append(link('Add or manage food', '../../Shop%20owner%20log%20in%20screen/food-reservation.html'), button('View bookings', () => { currentPage = 'bookings'; render(); }, true));
  page.append(hero, actions, element('h2', 'Your food'));
  if (!items.length) { empty(page, 'Your shop has not added any food yet.'); return; }
  const grid = element('div', undefined, 'grid');
  for (const item of items) {
    const card = element('article', undefined, 'card');
    card.append(element('h3', item.name), element('p', `${item.quantity} portions · ${money(item.salePrice)}`, 'muted'), element('p', item.soldOut || Number(item.quantity) <= 0 ? 'Sold out' : 'Available', 'status'));
    grid.append(card);
  }
  page.append(grid);
}
async function bookingsPage(page, expectedRole) {
  const owner = expectedRole === 'owner';
  heading(page, owner ? 'Your shop' : 'Your reservations', owner ? 'Bookings' : 'My bookings', owner ? 'Keep track of your customers’ pickups.' : 'See your upcoming pickups and previous orders.');
  let bookings;
  try { bookings = await api(owner ? '/api/owner/bookings' : '/api/my-bookings'); }
  catch (error) { if (error.status === 401) { goToSignIn(expectedRole); return; } throw error; }
  if (!bookings.length) empty(page, 'There are no bookings to show yet.');
  else {
    const grid = element('div', undefined, 'grid');
    for (const booking of bookings) {
      const card = element('article', undefined, 'card');
      const pickedUp = booking.status === 'PICKED_UP';
      card.append(element('h3', owner ? booking.productName : booking.foodName), element('p', owner ? `Customer: ${booking.customerName}` : `Shop: ${booking.shopName}`, 'muted'), element('p', `Booking #${booking.id} · Quantity: ${booking.quantity}`, 'muted'), element('p', `Total: ${money(booking.totalPrice)} · ${date(owner ? booking.reservedAt : booking.bookedAt)}`, 'muted'), element('p', pickedUp ? 'Picked up' : 'Awaiting pickup', 'status'));
      if (owner && !pickedUp) {
        const pickup = button('Mark as picked up', async () => {
          pickup.disabled = true;
          try { await api(`/api/owner/bookings/${encodeURIComponent(booking.id)}/pickup`, { method: 'POST' }); showMessage('Booking marked as picked up.'); await render(); }
          catch (error) { showMessage('Could not update the booking. Please try again.'); pickup.disabled = false; }
        });
        card.append(document.createElement('br'), pickup);
      }
      grid.append(card);
    }
    page.append(grid);
  }
  try { await markRead(expectedRole); } catch (error) { showMessage('Bookings loaded, but notifications could not be marked as read.'); }
}
async function accountPage(page, expectedRole) {
  const owner = expectedRole === 'owner';
  heading(page, owner ? 'Your shop' : 'Your details', 'My account', owner ? 'Your shop details in one place.' : 'Your account details in one place.');
  let user;
  try { user = await api(owner ? '/api/owner/me' : '/api/customer/me'); }
  catch (error) { if (error.status === 401) { goToSignIn(expectedRole); return; } throw error; }
  const card = element('div', undefined, 'card');
  card.append(element('h2', owner ? 'Shop profile' : 'Profile'));
  card.append(element('p', owner ? `Shop name: ${user.shopName}` : `Name: ${user.name}`, 'muted'));
  if (!owner) card.append(element('p', `Email: ${user.email}`, 'muted'));
  card.append(element('p', `Account type: ${owner ? 'Shop owner' : 'Customer'}`, 'muted'));
  const signOut = button('Sign out', async () => {
    signOut.disabled = true;
    try { await api(owner ? '/api/logout' : '/api/customer/logout', { method: 'POST' }); location.replace(owner ? '../../Shop%20owner%20log%20in%20screen/shop-owner-login.html' : '../index.html?v=customer-login'); }
    catch (error) { showMessage('Could not sign out. Please try again.'); signOut.disabled = false; }
  }, true);
  card.append(signOut); page.append(card);
}
async function render() {
  const run = ++renderNumber;
  const expectedRole = role;
  const targetPage = currentPage;
  document.querySelector('#customer-role').setAttribute('aria-pressed', String(role === 'customer'));
  document.querySelector('#owner-role').setAttribute('aria-pressed', String(role === 'owner'));
  document.querySelector('#bookings-label').textContent = role === 'owner' ? 'Bookings' : 'My bookings';
  document.querySelector('#app-home').href = role === 'owner' ? 'index.html?role=owner' : 'index.html';
  Object.entries(pages).forEach(([name, page]) => { page.hidden = name !== targetPage; });
  document.querySelectorAll('[data-page]').forEach(node => { if (node.dataset.page === targetPage) node.setAttribute('aria-current', 'page'); else node.removeAttribute('aria-current'); });
  const scratch = document.createElement('section'); scratch.id = pages[targetPage].id;
  pages[targetPage].replaceChildren(element('p', 'Loading…', 'muted'));
  try {
    // Check the correct account type before displaying any app page.
    try { await api(expectedRole === 'owner' ? '/api/owner/me' : '/api/customer/me'); }
    catch (error) {
      if (error.status !== 401) throw error;
      if (run === renderNumber) goToSignIn(expectedRole);
      return;
    }
    if (run !== renderNumber) return;
    if (targetPage === 'home') await (expectedRole === 'owner' ? ownerHome(scratch) : customerHome(scratch));
    else if (targetPage === 'bookings') await bookingsPage(scratch, expectedRole);
    else await accountPage(scratch, expectedRole);
    if (run === renderNumber) pages[targetPage].replaceChildren(...scratch.childNodes);
  } catch (error) { if (run === renderNumber) pages[targetPage].replaceChildren(element('p', 'Could not load this page. Please check your connection and try again.', 'empty')); }
  if (run === renderNumber) updateBadge(expectedRole);
}

async function openBooking(item) {
  selectedItem = item;
  form.reset();
  document.querySelector('#booking-error').textContent = '';
  document.querySelector('#booking-product').textContent = `${item.name} · ${money(item.salePrice)} each`;
  const quantity = document.querySelector('#quantity'); quantity.value = 1; quantity.max = item.quantity;
  updateTotal();
  try { await api('/api/customer/me'); }
  catch (error) { if (error.status === 401) { goToSignIn('customer'); return; } showMessage('Could not check your account. Please try again.'); return; }
  dialog.showModal();
}
function updateTotal() { document.querySelector('#booking-total').textContent = selectedItem ? `Total: ${money(Number(document.querySelector('#quantity').value) * Number(selectedItem.salePrice))}` : ''; }
document.querySelector('#quantity').addEventListener('input', updateTotal);
document.querySelector('#close-dialog').addEventListener('click', () => { if (!bookingInProgress) dialog.close(); });
dialog.addEventListener('cancel', event => { if (bookingInProgress) event.preventDefault(); });
form.addEventListener('submit', async event => {
  event.preventDefault();
  if (bookingInProgress) return;
  bookingInProgress = true;
  const submit = form.querySelector('[type=submit]'); submit.disabled = true;
  const close = document.querySelector('#close-dialog'); close.disabled = true;
  submit.textContent = 'Reserving your food…';
  document.querySelector('#booking-error').textContent = '';
  try {
    await api('/api/customer/me');
    const result = await api('/api/bookings', jsonPost({ itemId: selectedItem.id, quantity: Number(form.elements.quantity.value) }));
    dialog.close(); showMessage(`Booking #${result.id} requested. Total: ${money(result.totalPrice)}. Reserve by ${date(selectedItem.deadline)}.`); currentPage = 'bookings'; await render();
  } catch (error) { document.querySelector('#booking-error').textContent = error.status === 401 ? 'Your session has expired. Close this window and sign in again.' : error.status === 409 ? 'This item is no longer available in that quantity. Please refresh and try again.' : 'Could not make the booking. Please check your details and try again.'; }
  finally { bookingInProgress = false; submit.disabled = false; close.disabled = false; submit.textContent = 'Confirm booking →'; }
});
render();
// After signing out in another tab, a page restored from the back button checks the account again.
window.addEventListener('pageshow', event => { if (event.persisted) render(); });
setInterval(() => { if (!document.hidden) updateBadge(); }, 30000);
document.addEventListener('visibilitychange', () => { if (!document.hidden) updateBadge(); });
