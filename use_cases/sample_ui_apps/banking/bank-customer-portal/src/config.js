const config = {
  isBaseUrl: import.meta.env.VITE_IS_BASE_URL || 'https://is.demo.choreolabs.com',
  isClientId: import.meta.env.VITE_IS_CLIENT_ID || 'YOUR_CLIENT_ID',
  isClientSecret: import.meta.env.VITE_IS_CLIENT_SECRET || 'YOUR_CLIENT_SECRET',
  customerApiBase: import.meta.env.VITE_CUSTOMER_API_BASE || 'https://aio.demo.choreolabs.com/bankcustomerapi/1.0.0',
};

export default config;
