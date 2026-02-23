from flask import Flask, jsonify

print("server.py is running!")

app = Flask(__name__)

@app.route("/users")
def users():
    return jsonify({"users": ["user1", "user2", "user3"]})

if __name__ == "__main__":
    print("About to start Flask server...")
    app.run(host="0.0.0.0", port=5000, debug=True)
