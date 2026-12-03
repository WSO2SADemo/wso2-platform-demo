import ballerina/http;
import ballerina/io;
import ballerina/time;

// Customer API listener on port 8092
listener http:Listener customerListener = check new http:Listener(8092);

// Agent API listener on port 8093
listener http:Listener agentListener = check new http:Listener(8093);

// Customer-facing API service
service http:InterceptableService /travel/customer on customerListener {
    public function createInterceptors() returns JwtAssertionInterceptors {
        return jwtAssertionInterceptors();
    }


    function init() {
        io:println("Travel customer service initialized on port 8092");
    }

    resource function get health() returns http:Ok {
        return {body: {status: "UP"}};
    }

    // Search flights by origin/destination/date
    resource function post flights/search(@http:Payload FlightSearchRequest request) returns Flight[] {
        return flightDatabase.toArray().filter(f =>
            f.origin == request.origin && f.destination == request.destination
                && f.departureDate == request.departureDate);
    }

    // Search hotels by city/check-in/check-out
    resource function post hotels/search(@http:Payload HotelSearchRequest request) returns Hotel[] {
        return hotelDatabase.toArray().filter(h => h.city == request.city);
    }

    // Book a flight
    resource function post flights/book(@http:Payload FlightBookingRequest request) returns SuccessResponse|ErrorResponse {
        Flight? flight = flightDatabase[request.flightId];
        if flight is () {
            return {message: "No flight found with ID: " + request.flightId};
        }
        if flight.availableSeats < 1 {
            return {message: "No available seats on flight: " + request.flightId};
        }

        string bookingId = "BK-" + bookingCounter.toString();
        bookingCounter += 1;
        time:Utc currentTime = time:utcNow();

        bookingDatabase[bookingId] = {
            bookingId: bookingId,
            bookingType: "FLIGHT",
            referenceId: request.flightId,
            customerName: request.customerName,
            bookingDate: time:utcToString(currentTime).substring(0, 10),
            status: "CONFIRMED"
        };
        flight.availableSeats -= 1;
        flightDatabase[request.flightId] = flight;

        return {message: "Flight booked successfully. Booking ID: " + bookingId, success: true};
    }

    // Book a hotel
    resource function post hotels/book(@http:Payload HotelBookingRequest request) returns SuccessResponse|ErrorResponse {
        Hotel? hotel = hotelDatabase[request.hotelId];
        if hotel is () {
            return {message: "No hotel found with ID: " + request.hotelId};
        }
        if hotel.availableRooms < 1 {
            return {message: "No available rooms at hotel: " + request.hotelId};
        }

        string bookingId = "BK-" + bookingCounter.toString();
        bookingCounter += 1;
        time:Utc currentTime = time:utcNow();

        bookingDatabase[bookingId] = {
            bookingId: bookingId,
            bookingType: "HOTEL",
            referenceId: request.hotelId,
            customerName: request.customerName,
            checkInDate: request.checkInDate,
            checkOutDate: request.checkOutDate,
            bookingDate: time:utcToString(currentTime).substring(0, 10),
            status: "CONFIRMED"
        };
        hotel.availableRooms -= 1;
        hotelDatabase[request.hotelId] = hotel;

        return {message: "Hotel booked successfully. Booking ID: " + bookingId, success: true};
    }

    // Get a booking by ID
    resource function post bookings/get(@http:Payload BookingIdRequest request) returns Booking|ErrorResponse {
        Booking? booking = bookingDatabase[request.bookingId];
        if booking is () {
            return {message: "No booking found with ID: " + request.bookingId};
        }
        return booking;
    }
}

// Agent-facing API service
service http:InterceptableService /travel/agent on agentListener {
    public function createInterceptors() returns JwtAssertionInterceptors {
        return jwtAssertionInterceptors();
    }


    function init() {
        io:println("Travel agent service initialized on port 8093");
    }

    resource function get health() returns http:Ok {
        return {body: {status: "UP"}};
    }

    // List all bookings, any status
    resource function get bookings() returns Booking[] {
        return bookingDatabase.toArray();
    }

    // Update booking status
    resource function post booking/update(@http:Payload BookingUpdateRequest request) returns SuccessResponse|ErrorResponse {
        Booking? booking = bookingDatabase[request.bookingId];
        if booking is () {
            return {message: "No booking found with ID: " + request.bookingId};
        }
        booking.status = request.status;
        bookingDatabase[request.bookingId] = booking;
        return {message: "Booking " + request.bookingId + " updated to status: " + request.status, success: true};
    }
}
