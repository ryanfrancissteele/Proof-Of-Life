import React, { useState, useEffect } from 'react'

function App() {
  const [data, setData] = useState([{}])
  useEffect(() => {
    fetch("/users")
    .then(res => res.json())
    .then(data => {
      setData(data)
      console.log(data)
    })
    .catch(console.log)
  }, [])
  return (
    <div>
      {typeof data.users === 'undefined' ? (
        <p>Loading...</p>
      ) : (
        data.users.map((user, i) => (
          <div key={i}>{user}</div>
        ))
      )}
    </div>
  );
}

export default App
