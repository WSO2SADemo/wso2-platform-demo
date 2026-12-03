import ballerina/mcp;
import ballerina/time;

// MCP server listener on port 8094
@mcp:ServiceConfig {
    info: {
        name: "Travel MCP Server",
        version: "1.0.0"
    },
    sessionMode: mcp:STATELESS
}
service mcp:Service /mcp on new mcp:StreamableHttpListener(8094) {

    // ─── Customer Tools ───────────────────────────────────────────────────────

    # Search available flights by origin, destination, and departure date.
    # Returns flight ID, airline, times, price, and available seats.
    #
    # + origin - Origin airport/city code (e.g. NYC)
    # + destination - Destination airport/city code (e.g. LON)
    # + departureDate - Departure date, format YYYY-MM-DD
    # + return - List of matching flights or an error
    @mcp:Tool {
        description: "Search available flights by origin, destination, and departure date (format YYYY-MM-DD). Returns flight ID, airline, times, price, and available seats."
    }
    remote function searchFlights(string origin, string destination, string departureDate) returns Flight[]|error {
        return flightDatabase.toArray().filter(f =>
            f.origin == origin && f.destination == destination && f.departureDate == departureDate);
    }

    # Search available hotels by city, check-in date, and check-out date.
    # Returns hotel ID, name, price per night, rating, and available rooms.
    #
    # + city - City code (e.g. LON, PAR)
    # + checkInDate - Check-in date, format YYYY-MM-DD
    # + checkOutDate - Check-out date, format YYYY-MM-DD
    # + return - List of matching hotels or an error
    @mcp:Tool {
        description: "Search available hotels by city and stay dates (format YYYY-MM-DD). Returns hotel ID, name, price per night, rating, and available rooms."
    }
    remote function searchHotels(string city, string checkInDate, string checkOutDate) returns Hotel[]|error {
        return hotelDatabase.toArray().filter(h => h.city == city);
    }

    # Book a flight for a customer. Fails if the flight has no available seats.
    #
    # + flightId - The flight ID to book (e.g. FL-001)
    # + customerName - Name of the customer making the booking
    # + return - Success message with booking ID, or an error message string
    @mcp:Tool {
        description: "Book a flight for a customer. Fails if the flight has no available seats. Returns a booking ID on success."
    }
    remote function bookFlight(string flightId, string customerName) returns string|error {
        Flight? flight = flightDatabase[flightId];
        if flight is () {
            return "No flight found with ID: " + flightId;
        }
        if flight.availableSeats < 1 {
            return "No available seats on flight: " + flightId;
        }

        string bookingId = "BK-" + bookingCounter.toString();
        bookingCounter += 1;
        time:Utc currentTime = time:utcNow();

        bookingDatabase[bookingId] = {
            bookingId: bookingId,
            bookingType: "FLIGHT",
            referenceId: flightId,
            customerName: customerName,
            bookingDate: time:utcToString(currentTime).substring(0, 10),
            status: "CONFIRMED"
        };
        flight.availableSeats -= 1;
        flightDatabase[flightId] = flight;

        return "Flight booked successfully. Booking ID: " + bookingId;
    }

    # Book a hotel room for a customer. Fails if the hotel has no available rooms.
    #
    # + hotelId - The hotel ID to book (e.g. HT-001)
    # + customerName - Name of the customer making the booking
    # + checkInDate - Check-in date, format YYYY-MM-DD
    # + checkOutDate - Check-out date, format YYYY-MM-DD
    # + return - Success message with booking ID, or an error message string
    @mcp:Tool {
        description: "Book a hotel room for a customer. Fails if the hotel has no available rooms. Returns a booking ID on success."
    }
    remote function bookHotel(string hotelId, string customerName, string checkInDate,
            string checkOutDate) returns string|error {
        Hotel? hotel = hotelDatabase[hotelId];
        if hotel is () {
            return "No hotel found with ID: " + hotelId;
        }
        if hotel.availableRooms < 1 {
            return "No available rooms at hotel: " + hotelId;
        }

        string bookingId = "BK-" + bookingCounter.toString();
        bookingCounter += 1;
        time:Utc currentTime = time:utcNow();

        bookingDatabase[bookingId] = {
            bookingId: bookingId,
            bookingType: "HOTEL",
            referenceId: hotelId,
            customerName: customerName,
            checkInDate: checkInDate,
            checkOutDate: checkOutDate,
            bookingDate: time:utcToString(currentTime).substring(0, 10),
            status: "CONFIRMED"
        };
        hotel.availableRooms -= 1;
        hotelDatabase[hotelId] = hotel;

        return "Hotel booked successfully. Booking ID: " + bookingId;
    }

    # Get a booking's details by its booking ID.
    #
    # + bookingId - The booking ID to look up (e.g. BK-100)
    # + return - Booking details or an error message string
    @mcp:Tool {
        description: "Get a booking's details (type, reference, customer, dates, status) by its booking ID."
    }
    remote function getBooking(string bookingId) returns Booking|string|error {
        Booking? booking = bookingDatabase[bookingId];
        if booking is () {
            return "No booking found with ID: " + bookingId;
        }
        return booking;
    }

    // ─── Agent Tools ──────────────────────────────────────────────────────────

    # List all flight and hotel bookings in the system, any status.
    # Intended for agent/admin use.
    #
    # + return - Array of all bookings
    @mcp:Tool {
        description: "List all flight and hotel bookings in the system, any status (PENDING, CONFIRMED, CANCELLED). Intended for agent/admin use."
    }
    remote function listAllBookings() returns Booking[]|error {
        return bookingDatabase.toArray();
    }

    # Update the status of a booking by its booking ID.
    # Valid statuses: PENDING, CONFIRMED, CANCELLED. Intended for agent/admin use.
    #
    # + bookingId - The booking ID to update (e.g. BK-100)
    # + status - New status to set: PENDING, CONFIRMED, or CANCELLED
    # + return - Success message or an error message string
    @mcp:Tool {
        description: "Update the status of a booking by its booking ID. Valid statuses: PENDING, CONFIRMED, CANCELLED. Intended for agent/admin use."
    }
    remote function updateBookingStatus(string bookingId, string status) returns string|error {
        Booking? booking = bookingDatabase[bookingId];
        if booking is () {
            return "No booking found with ID: " + bookingId;
        }
        booking.status = status;
        bookingDatabase[bookingId] = booking;
        return "Booking " + bookingId + " updated to status: " + status;
    }
}
