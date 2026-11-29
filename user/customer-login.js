const loginForm = document.querySelector('#customer-login-form');
const registerForm = document.querySelector('#customer-register-form');
let creatingAccount = false;

// A remembered customer may already be signed in when this page opens.
async function checkCustomerSession() {
  try {
    const response = await fetch('/api/customer/me', { cache: 'no-store' });
    if (response.ok) location.replace('app/index.html');
  } catch (error) { /* Leave the sign-in form available if the server is unreachable. */ }
}
window.addEventListener('pageshow', checkCustomerSession);

function clearForm(form) {
  form.reset();
  form.querySelector('.login-message').textContent = '';
  const password = form.querySelector('input[name="password"]');
  const showButton = form.querySelector('.show-password');
  password.type = 'password';
  showButton.textContent = 'SHOW';
  showButton.setAttribute('aria-label', 'Show password');
}

document.querySelector('#toggle-mode').addEventListener('click', () => {
  creatingAccount = !creatingAccount;
  clearForm(loginForm);
  clearForm(registerForm);
  loginForm.hidden = creatingAccount;
  registerForm.hidden = !creatingAccount;
  document.querySelector('#form-eyebrow').textContent = creatingAccount ? 'NICE TO MEET YOU' : 'WELCOME BACK';
  document.querySelector('#form-title').textContent = creatingAccount ? 'Create your account.' : 'Sign in to your account.';
  document.querySelector('#form-description').textContent = creatingAccount ? 'Join your neighborhood food community.' : 'Your next favorite find is waiting.';
  document.querySelector('#toggle-prompt').textContent = creatingAccount ? 'Already have an account?' : 'New here?';
  document.querySelector('#toggle-mode').textContent = creatingAccount ? 'Sign in' : 'Create an account';
});

for (const form of [loginForm, registerForm]) {
  const passwordField = form.querySelector('input[name="password"]');
  form.querySelector('.show-password').addEventListener('click', event => {
    const showing = passwordField.type === 'password';
    passwordField.type = showing ? 'text' : 'password';
    event.currentTarget.textContent = showing ? 'HIDE' : 'SHOW';
    event.currentTarget.setAttribute('aria-label', showing ? 'Hide password' : 'Show password');
  });

  form.addEventListener('submit', async event => {
    event.preventDefault();
    const isRegistration = form === registerForm;
    const message = form.querySelector('.login-message');
    const nameField = form.querySelector('input[name="name"]');
    const emailField = form.querySelector('input[name="email"]');
    message.textContent = '';
    if (isRegistration && !nameField.value.trim()) { message.textContent = 'Please enter your name.'; nameField.focus(); return; }
    const button = form.querySelector('button[type="submit"]');
    button.disabled = true;
    const toggle = document.querySelector('#toggle-mode');
    toggle.disabled = true;
    try {
      const response = await fetch(isRegistration ? '/api/customer/register' : '/api/customer/login', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ name: nameField ? nameField.value.trim() : '', email: emailField.value.trim(), password: passwordField.value, rememberMe: form.elements.rememberMe.checked })
      });
      if (!response.ok) {
        if (response.status === 409) throw new Error(isRegistration ? 'This email already has an account. Please sign in, or use Shop owner sign in for a shop account.' : 'This is a shop owner account. Please use Shop owner sign in.');
        if (response.status === 401) throw new Error('Email or password is incorrect.');
        throw new Error('Could not complete your request. Please check your details and try again.');
      }
      location.href = 'app/index.html';
    } catch (error) { message.textContent = error.message || 'Could not connect. Please try again.'; }
    finally { button.disabled = false; toggle.disabled = false; }
  });
}
