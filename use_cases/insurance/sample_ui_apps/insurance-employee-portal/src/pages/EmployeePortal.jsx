import React from 'react';
import EmployeeDashboard from './EmployeeDashboard';

export default function EmployeePortal({ curitySession }) {
  return <EmployeeDashboard curitySession={curitySession} />;
}
